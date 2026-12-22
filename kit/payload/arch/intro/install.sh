#!/usr/bin/env bash
# Installs the Koroarch start-up intros on an Arch system made by Koroarch.   sudo bash install.sh
# It does not touch the boot menu (grub.cfg), Windows, your files or the EFI partition.
set -Eeuo pipefail
trap 'echo "ERROR at line $LINENO: $BASH_COMMAND" >&2' ERR
cd "$(dirname "$(readlink -f "$0")")"
[ "$(id -u)" = 0 ] || { echo "Run it with sudo: sudo bash install.sh"; exit 1; }
for c in mkinitcpio systemctl; do command -v $c >/dev/null || { echo "This is not an Arch system with $c."; exit 1; }; done
if [ -f SHA256SUMS ]; then sha256sum --quiet -c SHA256SUMS || { echo "A file is damaged. Copy the folder again."; exit 1; }; fi
clips=(clips/*.mp4); [ -f "${clips[0]}" ] || { echo "The clips folder has no intros."; exit 1; }
need=$(du -cm clips/*.mp4 | tail -1 | cut -f1); free=$(df --output=avail -m /boot | tail -1)
[ "$free" -gt $((need * 4 + 600)) ] || { echo "Not enough space: the intros are $need MB and are stored once per kernel."; exit 1; }

chmod 755 koroarch-player
for c in "${clips[@]}"; do ./koroarch-player bench "$c" >/dev/null || { echo "$c cannot be played."; exit 1; }; done

echo "--> Player and settings"
install -m755 koroarch-player koroarch-intros /usr/local/bin/
install -d /var/lib/koroarch /usr/share/koroarch/intros /etc/initcpio/install /etc/systemd/system/plymouth-start.service.d /etc/systemd/system/alsa-restore.service.d /etc/systemd/system/alsa-state.service.d
install -m644 "${clips[@]}" /usr/share/koroarch/intros/
install -m644 settings /usr/share/koroarch/intros/settings
install -m644 mkinitcpio-hook /etc/initcpio/install/koroarch-intro
install -m644 units/*.service /etc/systemd/system/
install -m644 units/plymouth.conf /etc/systemd/system/plymouth-start.service.d/koroarch-intro.conf
install -m644 units/alsa.conf /etc/systemd/system/alsa-restore.service.d/koroarch-intro.conf
install -m644 units/alsa.conf /etc/systemd/system/alsa-state.service.d/koroarch-intro.conf

# The earlier picture-by-picture intro: hundreds of images that made the start-up files big and the motion choppy.
if [ -d /usr/share/plymouth/themes/xbox-intro ]; then
  echo "--> Replacing the earlier intro"
  if [ -e /etc/systemd/system/plymouth-intro-hold.service ]; then systemctl disable plymouth-intro-hold.service; fi
  if command -v plymouth-set-default-theme >/dev/null && [ "$(plymouth-set-default-theme)" = xbox-intro ]; then plymouth-set-default-theme spinner; fi
fi
if [ -d /run/systemd/system ]; then systemctl daemon-reload; fi

echo "--> Start-up files"
koroarch-intros on
koroarch-intros shuffle
echo; koroarch-intros list
echo
echo "Done. Restart and choose Arch Linux to see it."
echo "If the screen ever stays black, choose \"Arch Linux (standard kernel, safe)\" and run: sudo koroarch-intros off"
