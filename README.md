# Koroarch

Installs Arch Linux next to Windows 11 with Secure Boot on, and gives it start-up intros recorded from your own consoles.

- **Dual boot from Windows:** checks the PC, shrinks C:, and installs Arch by itself after one restart. The downloads resume after a slow or broken connection.
- **Secure Boot stays on:** Microsoft-signed shim, Ubuntu's signed GRUB, and a key made on your PC that you approve once. See [docs/secure-boot-flow.html](docs/secure-boot-flow.html).
- **The desktop:** KDE Plasma with a macOS look, a Matrix boot menu, Brave, Alacritty, a drop-down terminal and Claude. The kernel is compiled for your processor.
- **Start-up intros:** records Xbox, PlayStation and PlayStation 2, creates in-between pictures up to 60 or 120 a second, and plays a different one at each start, with sound.

> **Back up your files first.** Koroarch changes disk partitions and boot settings. It is not code-signed, so Windows may warn about it.

## Use it

Run the installer on Windows 11 (64-bit, UEFI) and follow steps 1 to 5. The details, and what to do if something goes wrong, are in [installer/README.txt](installer/README.txt).

BIOS files and game discs are not included and are never downloaded. They must come from your own consoles.

## Modules

- **[KoroUITalgias](https://github.com/jose00735/KoroUITalgias)** (optional, a switch among the apps): changes the whole desktop into one from another time, and switches between them with one click. Koroarch fetches it from its own repository and builds its package on the new Arch. To add it later: `sudo KOROUI=1 koroarch-upgrade`.

## What is where

| Folder | Contents |
|---|---|
| `app/` | The Windows program, in Rust with [CPUI](https://github.com/DEEIX-AI/cpui). `studio.rs` cuts and improves the intros, `sound.rs` records their sound |
| `kit/` | The PowerShell and bash scripts that do the work. They are embedded in the program |
| `kit/payload/arch/` | Everything that runs in Arch: installer, upgrade, services, `intro/` for the start-up intros |
| `player/` | The small video player that shows an intro while Linux starts, in C |
| `installer/` | The Windows installer (NSIS) |
| `docs/` | How Secure Boot works here, and the project's decisions |

## Build it

On Linux, with Rust, mingw-w64, NSIS and zip:

```sh
rustup target add x86_64-pc-windows-gnu
cd app && cargo test && cd ..
installer/build.sh        # writes dist/Koroarch-<version>-windows.zip
player/build.sh           # only after changing player.c
```

The version is in `app/Cargo.toml`, `installer/setup.nsi` and `kit/payload/arch/VERSION`. A test checks that the program and the scripts agree.

`player/vm-test/` holds the scripts that boot the intros in QEMU. Their paths belong to the machine they were written on.

## Included files made by others

- `shimx64.efi` and `mmx64.efi` (shim 15.8, BSD) and `grubx64.efi` (GRUB 2.12, GPL 3 or later): Ubuntu's signed builds, unmodified. Sources: [shim](https://launchpad.net/ubuntu/+source/shim), [GRUB](https://launchpad.net/ubuntu/+source/grub2)
- `koroarch-player` contains parts of [FFmpeg 7.1](https://ffmpeg.org) (LGPL 2.1 or later) and [tinyalsa](https://github.com/tinyalsa/tinyalsa) (BSD, slightly modified in `player/ta`)
- `SDL3.dll`: [SDL 3](https://libsdl.org) (zlib license)

Xbox, PlayStation and PlayStation 2 are trademarks of their owners. This project is not connected to them.
