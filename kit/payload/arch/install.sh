#!/usr/bin/env bash
# Koroarch, stage 2: installs Arch Linux into ONE pre-created partition.
# Safe to run again at any time: it finds out what is already there and continues from that point.
set -Eeuo pipefail
trap 'echo "ERROR at line $LINENO: $BASH_COMMAND" >&2' ERR
cd "$(dirname "$(readlink -f "$0")")"
# shellcheck source=/dev/null
source ./answers.env
source ./download.sh
source ./lib.sh
STAGE=${STAGE:-/run/archiso/bootmnt}
T=/mnt
MODE=install
STEP=0; TOTAL=11
step() { STEP=$((STEP + 1)); printf '\n\033[1;32m[%d/%d] %s\033[0m\n' "$STEP" "$TOTAL" "$*"; }

step "Checking the target partition"
release_target
ROOT_DEV=$(readlink -f "/dev/disk/by-partuuid/$ROOT_PARTUUID")
ESP_DEV=$(readlink -f "/dev/disk/by-partuuid/$ESP_PARTUUID")
check_root_partition "$ROOT_DEV" "$ROOT_BYTES"
check_esp "$ESP_DEV"
mount -o remount,rw "$STAGE"
echo started > "$STAGE/archinst/STARTED"; sync

step "Looking for an earlier installation"
FOUND=empty
if [ "$(blkid -p -s LABEL -o value "$ROOT_DEV" || true)" = ARCHROOT ]; then
  e2fsck -p "$ROOT_DEV" || true
  if mount "$ROOT_DEV" $T; then FOUND=$(installed_state $T); fi
fi
case $FOUND in
  empty) echo "None. This is a new installation." ;;
  download | base)
    if [ "$FOUND" = download ]; then
      saved=$(du -sh $T/var/cache/pacman 2>/dev/null | tail -1 | cut -f1 || true)
      what="It stopped while getting or installing packages. $saved is already downloaded."
    else what="All base packages are installed. The settings and the apps are left."; fi
    banner "AN UNFINISHED ARCH INSTALLATION WAS FOUND" "$what" "" \
      "[C]  Continue it (chosen by itself in 30 seconds)" "[N]  Start from zero and download everything again" "[S]  Stop and restart"
    ask CNS C 30
    case $REPLY_KEY in N) FOUND=empty ;; S) exit "$STOPPED" ;; esac ;;
  complete)
    banner "A FINISHED ARCH INSTALLATION WAS FOUND" "" \
      "[U]  Upgrade Koroarch's part of it. Your files, apps and passwords stay." \
      "[N]  Delete it and install Arch again (asks once more)" "[S]  Stop and restart"
    ask UNS '' 0
    case $REPLY_KEY in
      U) MODE=upgrade ;;
      S) exit "$STOPPED" ;;
      N) read -r -p "Everything stored in Arch will be lost. Type ERASE to confirm: " sure < "$TTY"
         [ "$sure" = ERASE ] || { echo "Not confirmed."; exit "$STOPPED"; }
         FOUND=empty ;;
    esac ;;
esac

step "Connecting to the internet"
connect_network
timedatectl set-ntp true || true

step "Preparing the package manager"
for _ in $(seq 90); do systemctl is-active --quiet pacman-init.service && break; sleep 2; done
if ! grep -q '^Server' /etc/pacman.d/mirrorlist; then
  # shellcheck disable=SC2016
  echo 'Server = https://geo.mirror.pkgbuild.com/$repo/os/$arch' > /etc/pacman.d/mirrorlist
fi
sed -i 's/^#\?ParallelDownloads.*/ParallelDownloads = 3/' /etc/pacman.conf
grep -q '^DisableDownloadTimeout' /etc/pacman.conf || sed -i 's/^\[options\]/[options]\nDisableDownloadTimeout/' /etc/pacman.conf
net_step "UPDATING THE PACKAGE KEYS" pacman -Sy --noconfirm --needed archlinux-keyring

if [ "$FOUND" = empty ]; then
  step "Formatting the Arch partition (only this one: $ROOT_DEV)"
  release_target
  # The two disabled features keep the disk readable by every GRUB 2.x.
  mkfs.ext4 -F -q -L ARCHROOT -O '^metadata_csum_seed,^orphan_file' "$ROOT_DEV"
  mount "$ROOT_DEV" $T
elif [ "$FOUND" = download ]; then
  step "Keeping the downloaded packages"
  set_aside $T
else
  step "Keeping the installed system"
fi

if [ "$FOUND" = empty ] || [ "$FOUND" = download ]; then
  step "Downloading and installing the base system and the desktop"
  mapfile -t want < <(package_list)
  mapfile -t have < <(available_packages "${want[@]}")
  fails=0
  while true; do
    fetch_all $T "${have[@]}"
    if pacstrap -K $T "${have[@]}"; then break; fi
    # The downloaded packages stay; only the half-installed system is moved aside.
    release_target; mount "$ROOT_DEV" $T; set_aside $T
    if online; then
      fails=$((fails + 1))
      if [ $fails -ge 3 ]; then echo "Installing the packages failed three times. The lines above say why."; exit 1; fi
      echo "Trying again with the packages already downloaded."
    else
      offer_continue "INSTALLING THE PACKAGES" "The downloaded packages are saved on this disk."
    fi
  done
  mount --mkdir "$ESP_DEV" $T/efi
  { echo '# /etc/fstab'; genfstab -U $T; } > $T/etc/fstab
  install -d $T/var/lib/koroarch; date > $T/var/lib/koroarch/base-done; sync
else
  step "The base system is already installed"
  mount --mkdir "$ESP_DEV" $T/efi
fi

if [ $MODE = upgrade ]; then
  step "Upgrading Koroarch's part of the installation"
  install -d -m700 $T/root/koroarch-new
  cp -r ./. $T/root/koroarch-new/
  rm -f /mnt/root/koroarch-new/answers.env /mnt/root/koroarch-new/mok.key
  arch-chroot $T bash /root/koroarch-new/upgrade.sh
else
  step "Copying settings"
  install -d -m700 $T/root/archinst
  cp -r ./. $T/root/archinst/
  cp -L /etc/pacman.d/mirrorlist $T/etc/pacman.d/mirrorlist

  step "Configuring the system, boot menu and Secure Boot"
  arch-chroot $T bash /root/archinst/configure.sh

  step "Installing Brave, Claude and the Mac look (compiling some apps takes a while)"
  while ! arch-chroot $T bash /root/archinst/apps.sh; do
    banner "SOME EXTRAS COULD NOT BE INSTALLED" "$(paste -sd, $T/var/lib/koroarch/missing 2>/dev/null)" "" \
      "Arch itself is ready, and finished downloads are kept." "" "[C]  Try those again now" \
      "[F]  Finish without them (chosen by itself in 10 minutes)" "     Later, in Arch, 'sudo koroarch-upgrade' installs what is missing."
    ask CF F 600
    [ "$REPLY_KEY" = C ] || break
  done
fi

step "Switching the boot menu to Arch + Windows"
ROOT_UUID=$(blkid -s UUID -o value "$ROOT_DEV")
for f in vmlinuz-linux initramfs-linux.img grub/grub.cfg grub/grubenv; do
  [ -s "$T/boot/$f" ] || { echo "/boot/$f is missing"; exit 1; }
done
sbverify_in_target
# shellcheck disable=SC2016
printf 'search --no-floppy --fs-uuid --set=root %s\nset prefix=($root)/boot/grub\nconfigfile ($root)/boot/grub/grub.cfg\n' "$ROOT_UUID" > $T/efi/EFI/ubuntu/grub.new
mv -f $T/efi/EFI/ubuntu/grub.new $T/efi/EFI/ubuntu/grub.cfg
install -d $T/var/log $T/var/lib/koroarch
cp install.log $T/var/log/koroarch.log 2>/dev/null || true
cp VERSION $T/var/lib/koroarch/complete
find $T/var/cache/pacman -type f -delete
shred -u /mnt/root/archinst/answers.env /mnt/root/archinst/mok.key 2>/dev/null || true
rm -rf /mnt/root/archinst /mnt/root/koroarch-new /mnt/koroarch-old-*
shred -u "$STAGE/archinst/answers.env" "$STAGE/archinst/mok.key" 2>/dev/null || true
rm -f "${STAGE:?}/archinst/answers.env" "${STAGE:?}/archinst/mok.key" "${STAGE:?}/archinst/STARTED"; sync
release_target

printf '\n\033[1;32mArch Linux is ready. Restarting into the Matrix menu in 15 seconds...\033[0m\n'
sleep 15
systemctl reboot
