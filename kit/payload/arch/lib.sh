# shellcheck shell=bash
# Helpers for install.sh. The two check_ functions are what protects Windows.

retry() { local n=$1 i; shift; for ((i = 1; i <= n; i++)); do "$@" && return 0; echo "Attempt $i/$n failed, retrying..."; sleep $((i * 5)); done; return 1; }

LINUX_FS_GUID=0fc63daf-8483-4772-8e79-3d69d8477de4
ESP_GUID=c12a7328-f81f-11d2-ba4b-00a0c93ec93b

check_root_partition() { # device, expected bytes
  local dev=$1 want=$2 type size fs label
  [ -b "$dev" ] || { echo "Target partition not found."; return 1; }
  if findmnt -S "$dev" >/dev/null; then echo "$dev is in use."; return 1; fi
  type=$(blkid -p -s PART_ENTRY_TYPE -o value "$dev" || true)
  size=$(blockdev --getsize64 "$dev")
  fs=$(blkid -p -s TYPE -o value "$dev" || true)
  label=$(blkid -p -s LABEL -o value "$dev" || true)
  [ "${type,,}" = "$LINUX_FS_GUID" ] || { echo "$dev is not marked as a Linux partition. Refusing to format it."; return 1; }
  [ "$size" = "$want" ] || { echo "$dev has an unexpected size ($size, expected $want). Refusing to format it."; return 1; }
  if [ -n "$fs" ] && [ "$label" != ARCHROOT ]; then echo "$dev already contains data ($fs). Refusing to format it."; return 1; fi
  echo "OK: $dev is the empty partition created for Arch."
}

check_esp() {
  local dev=$1 type tmp
  type=$(blkid -p -s PART_ENTRY_TYPE -o value "$dev" || true)
  [ "${type,,}" = "$ESP_GUID" ] || { echo "$dev is not an EFI partition."; return 1; }
  tmp=$(mktemp -d); mount -o ro "$dev" "$tmp"
  if [ ! -f "$tmp/EFI/Microsoft/Boot/bootmgfw.efi" ]; then umount "$tmp"; echo "The Windows boot files are not on $dev."; return 1; fi
  umount "$tmp"; echo "OK: $dev is the Windows EFI partition (it will not be formatted)."
}

online() { curl -s -o /dev/null -m 10 https://geo.mirror.pkgbuild.com/ || curl -s -o /dev/null -m 10 https://archlinux.org/; }
connect_network() {
  local i dev
  while true; do
    for i in $(seq 8); do online && { echo "Online."; return 0; }; sleep 2; done
    if [ -n "${WIFI_SSID:-}" ]; then
      rfkill unblock wifi || true; systemctl start iwd || true; sleep 3
      for dev in /sys/class/net/*/wireless; do
        dev=$(basename "$(dirname "$dev")")
        iwctl station "$dev" scan || true; sleep 5
        iwctl ${WIFI_PASS:+--passphrase "$WIFI_PASS"} station "$dev" connect "$WIFI_SSID" || true
      done
      for i in $(seq 20); do online && { echo "Online over Wi-Fi."; return 0; }; sleep 2; done
    fi
    offer_continue "CONNECTING TO THE INTERNET" "You can also plug in a network cable now."
  done
}

# Closes everything an earlier attempt in this session left open on the target.
release_target() {
  local i
  for i in 1 2 3; do
    findmnt "$T" >/dev/null 2>&1 || return 0
    pkill -x gpg-agent || true; pkill -x keyboxd || true; pkill -x dirmngr || true
    umount -R "$T" 2>/dev/null || sleep $((i * 2))
  done
  if findmnt "$T" >/dev/null 2>&1; then echo "$T is still in use. Restart and choose Continue in the menu."; return 1; fi
}

# What is on the mounted Arch partition? Prints: empty | download | base | complete
installed_state() {
  local r=$1
  if [ -e "$r/var/lib/koroarch/complete" ]; then echo complete
  elif [ -s "$r/etc/koroarch.conf" ] && [ -s "$r/boot/grub/grub.cfg" ]; then
    # Version 0.1 left no marker. A journal on disk means that system has already been used.
    if compgen -G "$r/var/log/journal/*/system.journal" >/dev/null; then echo complete; else echo base; fi
  elif [ -e "$r/var/lib/koroarch/base-done" ]; then echo base
  elif [ -d "$r/var/cache/pacman" ] || [ -d "$r/koroarch-old-1" ]; then echo download
  else echo empty; fi
}

# Moves a half-installed system out of the way and keeps the downloaded packages. Nothing is deleted here:
# the old folders wait in koroarch-old-N until the new installation has finished.
set_aside() { # mounted root
  local r=${1:?} n=1 e name
  if ! mountpoint -q "$r"; then echo "$r is not the mounted Arch partition."; return 1; fi
  if [ "$(findmnt -Rn -o TARGET "$r" | wc -l)" != 1 ]; then echo "Something else is mounted inside $r."; return 1; fi
  while [ -e "$r/koroarch-old-$n" ]; do n=$((n + 1)); done
  mkdir "$r/koroarch-old-$n"
  for e in "$r"/* "$r"/.[!.]*; do
    [ -e "$e" ] || [ -L "$e" ] || continue
    name=${e##*/}
    case $name in lost+found | koroarch-old-*) continue ;; esac
    mv "$e" "$r/koroarch-old-$n/"
  done
  mkdir -p "$r/var/cache"
  # Take the packages back from the newest copy that has them (also after an interrupted move).
  while [ $n -ge 1 ]; do
    if [ -d "$r/koroarch-old-$n/var/cache/pacman" ]; then mv "$r/koroarch-old-$n/var/cache/pacman" "$r/var/cache/pacman"; break; fi
    n=$((n - 1))
  done
}

package_list() {
  cat <<'P'
base
base-devel
linux
linux-headers
linux-firmware
amd-ucode
grub
efibootmgr
mokutil
sbsigntools
dosfstools
e2fsprogs
networkmanager
bluez
bluez-utils
wireless-regdb
pipewire
pipewire-pulse
pipewire-alsa
pipewire-jack
wireplumber
plasma-meta
plasma-login-manager
sddm
dolphin
ark
kate
gwenview
okular
spectacle
kcalc
qt6-tools
qt6-multimedia-ffmpeg
kvantum
alacritty
yakuake
mesa
vulkan-radeon
noto-fonts
noto-fonts-emoji
inter-font
ttf-jetbrains-mono-nerd
plymouth
ffmpeg
pngquant
zram-generator
power-profiles-daemon
fwupd
git
curl
wget
nano
vim
man-db
rsync
unzip
pacman-contrib
devtools
reflector
gtk3
nss
libsecret
libnotify
libxss
xdg-utils
qemu-system-x86
edk2-ovmf
virtiofsd
P
}
# Prints only packages that exist, so a renamed extra cannot break the installation. Core ones are mandatory.
available_packages() {
  local p must=" base linux linux-firmware sbsigntools networkmanager plasma-meta plymouth alacritty "
  for p in "$@"; do
    if pacman -Sp "$p" >/dev/null 2>&1; then echo "$p"
    elif [[ $must == *" $p "* ]]; then echo "Required package $p was not found." >&2; kill -s TERM $$; return 1
    else echo "Skipping $p (not in the repositories any more)." >&2; fi
  done
}
sbverify_in_target() { arch-chroot /mnt sbverify --cert /etc/secureboot/MOK.crt /boot/vmlinuz-linux; }
