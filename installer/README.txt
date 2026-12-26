KOROARCH - Arch Linux next to Windows 11, with Secure Boot on

START
  1. Back up your important files to another drive.
  2. Run Koroarch.exe and accept the administrator prompt.
     The program is not code-signed, so Windows SmartScreen may warn you.
  3. Follow steps 1 to 5 in the window. "Check this PC" changes nothing.

AFTER THE RESTART (Secure Boot on)
  Press Esc on the text screen. On the blue screen, press a key within 10 seconds, then choose:
  Enroll key from disk > ARCHSTAGE > ENROLL_THIS_KEY.cer > Continue > Yes > Reboot
  Arch then installs by itself and restarts into the Matrix menu.

SLOW INTERNET, OR AN INSTALLATION THAT STOPPED
  The installer tells you when the internet is too slow and asks: C continues, W changes the Wi-Fi, S stops.
  Everything downloaded stays on the Arch partition, half-finished files included. To go on another day,
  choose "Continue installing Arch Linux" in the start menu.

UPGRADING AN EARLIER KOROARCH INSTALLATION
  Your boot menu file is kept as it is. Run the new Koroarch.exe. The check finds the earlier installation and step 5 offers "Upgrade".
  - Not finished: restart and choose "Continue installing Arch Linux".
  - Already installed: in Arch, run  sudo bash /efi/EFI/ArchLinux/upgrade/upgrade.sh

START-UP INTROS (step 4)
  Records Xbox, PlayStation and PlayStation 2 with their sound, from emulators that Koroarch downloads and
  BIOS files that you provide. Your graphics card then smooths and encodes them. "Export for Arch" makes
  koroarch-intros.tar.gz. In Arch, in the folder that holds it:
      tar xf koroarch-intros.tar.gz
      sudo bash koroarch-intros/install.sh
  While it records, Koroarch closes AMD's software so its corner notification stays out of the clip, and
  starts it again afterwards. The display driver keeps running.
  A different intro plays at each start, on every wired speaker. The boot menu is not changed.
  If the screen stays black, choose "Arch Linux (standard kernel, safe)" and run: sudo koroarch-intros off

IF SOMETHING GOES WRONG
  - Windows does not appear: press F12 at power-on (Gigabyte) and choose "Windows Boot Manager".
  - The Arch installation stops: restart. Windows becomes the default in the menu.
  - To undo everything: open Koroarch in Windows and use "Remove Arch".

IN ARCH
  F12                          drop-down terminal
  Alt+Space                    search, like Spotlight
  koroarch-look                apply the look again (koroarch-look whitesur: always the macOS look)
  koroui                       KoroUITalgias, if you chose it: switch between desktops from other times
  sudo KOROUI=1 koroarch-upgrade   add KoroUITalgias later
  koroarch-intros              list, add, remove, volume, on and off (start-up intros)
  sudo kernel-zen3-build       rebuild the tuned kernel now (updates queue it by themselves)
  sudo claude-desktop-update   update the Claude desktop app
  sudo koroarch-upgrade        install apps that are still missing
  Boot menu file: /boot/grub/grub.cfg (edit it directly, do not run grub-mkconfig)

INCLUDED THIRD-PARTY FILES
  shim 15.8 and GRUB 2.12 are Ubuntu's signed builds, unmodified (packages shim-signed 1.58+15.8-0ubuntu1
  and grub-efi-amd64-signed 1.202.5+2.12-1ubuntu7.3). Source: https://launchpad.net/ubuntu/+source/shim
  and https://launchpad.net/ubuntu/+source/grub2. The interface uses CPUI (Apache-2.0).
  The intro player contains parts of FFmpeg 7.1 (LGPL 2.1 or later, https://ffmpeg.org) and tinyalsa (BSD).
  Sound is recorded through SDL 3 (zlib license, https://libsdl.org).
  Its source and build script are in the source package, folder player.
