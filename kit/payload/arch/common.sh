# shellcheck shell=bash
# Used by the installation and by upgrades: everything Koroarch itself owns on the Arch system.

install_automation() { # run from the kit folder
  install -m755 bin/* /usr/local/bin/
  install -d /etc/pacman.d/hooks /boot/grub/themes /etc/koroarch /var/lib/koroarch
  install -m644 hooks/*.hook /etc/pacman.d/hooks/
  install -m644 units/*.service units/*.timer /etc/systemd/system/
  sed -i -e 's/^#Color/Color/' -e 's/^#\?ParallelDownloads.*/ParallelDownloads = 5/' /etc/pacman.conf
  # Slow connections: pacman waits instead of giving up after ten slow seconds.
  grep -q '^DisableDownloadTimeout' /etc/pacman.conf || sed -i 's/^\[options\]/[options]\nDisableDownloadTimeout/' /etc/pacman.conf
  cp -r theme/matrix /boot/grub/themes/
}

write_boot_menu() {
  local uuid; uuid=$(findmnt -no UUID /)
  [ -s /boot/grub/grub.cfg ] && cp /boot/grub/grub.cfg /boot/grub/grub.cfg.old
  sed -e "s/@ROOT@/$uuid/g" -e "s/@DEFAULT@/$GRUB_DEFAULT/g" grub.cfg.in > /boot/grub/grub.cfg.new
  mv -f /boot/grub/grub.cfg.new /boot/grub/grub.cfg
  [ -s /boot/grub/grubenv ] || grub-editenv /boot/grub/grubenv create
}

# An upgrade never replaces a boot menu that is already there, because it may hold your own changes.
keep_boot_menu() {
  if [ ! -s /boot/grub/grub.cfg ]; then write_boot_menu; return; fi
  sed -e "s/@ROOT@/$(findmnt -no UUID /)/g" -e "s/@DEFAULT@/$GRUB_DEFAULT/g" grub.cfg.in > /boot/grub/grub.cfg.koroarch
  if ! cmp -s /boot/grub/grub.cfg /boot/grub/grub.cfg.koroarch; then echo "Your boot menu was kept as it is. Koroarch's own version is in /boot/grub/grub.cfg.koroarch."; fi
}

# Keeps this version on the system, without any password, so 'koroarch-upgrade' can finish or repair things later.
save_kit() {
  install -d /usr/share/koroarch
  if [ "$PWD" != /usr/share/koroarch/kit ]; then
    install -d /usr/share/koroarch/kit
    cp -r VERSION ./*.sh grub.cfg.in bin bin-user hooks units skel theme intro /usr/share/koroarch/kit/
  fi
  {
    echo "# Koroarch settings (no passwords)"
    for v in USER_NAME LOCALE KEYMAP XKB_LAYOUT KERNEL GRUB_DEFAULT QUAKE KOROUI CLAUDE_CODE CLAUDE_DESKTOP CLAUDE_WEB; do printf '%s=%q\n' "$v" "${!v}"; done
  } > /etc/koroarch/answers.env
}
