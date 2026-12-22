#!/usr/bin/env bash
# Koroarch, stage 3: runs inside the new system.
set -Eeuo pipefail
trap 'echo "ERROR at line $LINENO: $BASH_COMMAND" >&2' ERR
cd /root/archinst
# shellcheck source=/dev/null
source ./answers.env
source ./common.sh

# --- Language, time, name ---
ln -sf "/usr/share/zoneinfo/$TIMEZONE" /etc/localtime
printf '0.0 0 0.0\n0\nLOCAL\n' > /etc/adjtime          # Windows keeps the clock in local time
sed -i -e 's/^#en_US.UTF-8/en_US.UTF-8/' -e "s/^#$LOCALE/$LOCALE/" /etc/locale.gen
locale-gen
echo "LANG=$LOCALE" > /etc/locale.conf
echo "KEYMAP=$KEYMAP" > /etc/vconsole.conf
echo "$HOST_NAME" > /etc/hostname
install -d /etc/X11/xorg.conf.d
cat > /etc/X11/xorg.conf.d/00-keyboard.conf <<K
Section "InputClass"
    Identifier "system-keyboard"
    MatchIsKeyboard "on"
    Option "XkbLayout" "$XKB_LAYOUT"
EndSection
K

# --- User ---
id "$USER_NAME" >/dev/null 2>&1 || useradd -m -G wheel,video,input,kvm -s /bin/bash "$USER_NAME"
usermod -p "$PASS_HASH" "$USER_NAME"
passwd -l root >/dev/null
echo '%wheel ALL=(ALL:ALL) ALL' > /etc/sudoers.d/10-wheel; chmod 440 /etc/sudoers.d/10-wheel
id builder >/dev/null 2>&1 || useradd -r -m -d /var/lib/builder -s /usr/bin/nologin builder

# --- Pacman, memory, services ---
printf '[zram0]\nzram-size = min(ram / 2, 8192)\ncompression-algorithm = zstd\n' > /etc/systemd/zram-generator.conf
echo vhost_vsock > /etc/modules-load.d/vhost_vsock.conf
if [ -n "${WIFI_SSID:-}" ]; then
  f=/etc/NetworkManager/system-connections/wifi.nmconnection
  { printf '[connection]\nid=%s\ntype=wifi\n\n[wifi]\nmode=infrastructure\nssid=%s\n' "$WIFI_SSID" "$WIFI_SSID"
    [ -n "${WIFI_PASS:-}" ] && printf '\n[wifi-security]\nkey-mgmt=wpa-psk\npsk=%s\n' "$WIFI_PASS"
    printf '\n[ipv4]\nmethod=auto\n\n[ipv6]\nmethod=auto\n'; } > "$f"
  chmod 600 "$f"
fi
systemctl enable NetworkManager bluetooth fstrim.timer systemd-timesyncd power-profiles-daemon
if [ -f /usr/lib/systemd/system/plasmalogin.service ]; then systemctl enable --force plasmalogin.service; else systemctl enable --force sddm.service; fi
systemctl set-default graphical.target

# --- Secure Boot: your key signs every kernel, automatically ---
install -d -m700 /etc/secureboot
install -m600 mok.key /etc/secureboot/MOK.key
install -m644 mok.crt /etc/secureboot/MOK.crt
install -m644 ENROLL_THIS_KEY.cer /etc/secureboot/MOK.cer
install_automation

# --- Start-up picture and initramfs ---
cat > /etc/mkinitcpio.conf.d/koroarch.conf <<'M'
MODULES=(amdgpu)
HOOKS=(base systemd plymouth autodetect microcode modconf kms keyboard sd-vconsole block filesystems fsck)
M
plymouth-set-default-theme spinner
if [ -d clips ]; then
  # The intros replace the spinner. If anything about them fails, Arch still starts with the plain picture.
  mkdir -p intro/clips; mv clips/*.mp4 intro/clips/
  bash intro/install.sh || { echo "WARNING: the intros could not be installed; using the plain start-up picture." >&2; mkinitcpio -P; sign-kernels; }
else
  mkinitcpio -P
  sign-kernels
fi

# --- Boot menu (Matrix) ---
write_boot_menu
printf 'swap_partuuid=%s\nkernel=%s\n' "$STAGE_PARTUUID" "$KERNEL" > /etc/koroarch.conf
systemctl enable koroarch-firstboot.service
[ "$KERNEL" = zen3 ] && systemctl enable kernel-zen3-build.timer
[ "$CLAUDE_DESKTOP" = 1 ] && systemctl enable claude-desktop-update.timer
save_kit
