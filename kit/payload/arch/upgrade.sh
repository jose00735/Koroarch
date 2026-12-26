#!/usr/bin/env bash
# Upgrades Koroarch's own part of an installed Arch and installs apps that are still missing.
# It does not touch your files, passwords, desktop layout or Windows.
set -Eeuo pipefail
trap 'echo "ERROR at line $LINENO: $BASH_COMMAND" >&2' ERR
[ "$(id -u)" = 0 ] || { echo "Run it with sudo."; exit 1; }
cd "$(dirname "$(readlink -f "$0")")"
[ -s /etc/koroarch.conf ] || { echo "This Arch was not installed by Koroarch."; exit 1; }
source ./common.sh

old=$(cat /var/lib/koroarch/complete 2>/dev/null || echo "0.1"); new=$(cat VERSION)
echo "Koroarch $old -> $new"

koroui=${KOROUI:-}
if [ -s /etc/koroarch/answers.env ]; then
  # shellcheck source=/dev/null
  source /etc/koroarch/answers.env
else # version 0.1 did not save its settings, so they are read from the system
  USER_NAME=$(id -nu 1000)
  LOCALE=$(sed -n 's/^LANG=//p' /etc/locale.conf); KEYMAP=$(sed -n 's/^KEYMAP=//p' /etc/vconsole.conf)
  XKB_LAYOUT=$(sed -n 's/.*XkbLayout" "\([^"]*\)".*/\1/p' /etc/X11/xorg.conf.d/00-keyboard.conf)
  KERNEL=$(sed -n 's/^kernel=//p' /etc/koroarch.conf)
  GRUB_DEFAULT=$(sed -n 's/^if \[ "\([a-z]*\)" = "last" \].*/\1/p' /boot/grub/grub.cfg)
  QUAKE=yakuake CLAUDE_CODE=1 CLAUDE_DESKTOP=1 CLAUDE_WEB=1
fi
# KoroUITalgias is optional: sudo KOROUI=1 koroarch-upgrade adds it, KOROUI=0 stops updating it
if [ -n "$koroui" ]; then KOROUI=$koroui
elif [ -z "${KOROUI:-}" ]; then KOROUI=0; for p in korouitalgias cupertino-surf; do if pacman -Q $p >/dev/null 2>&1; then KOROUI=1; fi; done; fi
GRUB_DEFAULT=${GRUB_DEFAULT:-last} KERNEL=${KERNEL:-linux} XKB_LAYOUT=${XKB_LAYOUT:-us}
id "$USER_NAME" >/dev/null

echo "--> Scripts, services and boot menu"
install_automation
keep_boot_menu
save_kit
if [ -d /run/systemd/system ]; then systemctl daemon-reload; fi
if [ "$KERNEL" = zen3 ]; then systemctl enable kernel-zen3-build.timer; fi
sign-kernels
if [ -d intro/clips ]; then echo "--> Start-up intros"; bash intro/install.sh; fi

echo "--> Apps that are missing"
rc=0
bash ./apps.sh || rc=$?
if [ "$CLAUDE_DESKTOP" = 1 ]; then systemctl enable claude-desktop-update.timer; fi
echo "$new" > /var/lib/koroarch/complete
if [ -f /efi/EFI/ArchLinux/upgrade/VERSION ]; then rm -rf /efi/EFI/ArchLinux/upgrade; fi

echo
if [ $rc -eq 0 ]; then echo "Koroarch $new is in place and nothing is missing."
else echo "Koroarch $new is in place. Still missing: $(paste -sd, /var/lib/koroarch/missing)."; echo "Run 'sudo koroarch-upgrade' to try those again; finished downloads are kept."; fi
