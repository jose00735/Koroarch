# Koroarch decisions (21 December 2026)

| Topic | Decision | Chosen by |
|---|---|---|
| PC | Desktop: Ryzen 9 5950X, RX 6800 XT, Gigabyte X570 AORUS Elite WiFi | Jose |
| Method | Prepare in Windows, install automatically after one restart | Jose |
| Interface | Portable compiled program, built with CPUI, driving PowerShell scripts | Jose |
| Disk | Take 60 GB from C: | Jose |
| BitLocker | Off (the program checks) | Jose |
| Encryption of Arch | None | Jose |
| Secure Boot | On: Microsoft-signed shim plus your own key | Jose |
| Boot menu | GRUB in UEFI mode, Matrix theme, starts the last system used | Jose |
| Kernel | Compiled on the PC for its processor; standard kernel kept as fallback | Jose |
| Desktop | KDE Plasma, with WhiteSur (macOS look) or the optional module KoroUITalgias, which has its own repository | Jose |
| Terminals | Alacritty, plus Yakuake on F12 | Jose |
| Browser | Brave | Jose |
| Claude | Claude Code, desktop app, and claude.ai as a Brave app | Jose |
| Language, keyboard | English, US | Jose |
| Start-up animation | Your own recording, made with your xemu files | Jose |
| Time zone | America/Bogota | Default |
| File system | ext4, plus 4 GB swap reusing the installer partition | Default |
| Hibernation, Fast Startup | Turned off in Windows, needed for safe dual boot | Default |
| CPU security protections | Left on, at a small speed cost | Default |
| Clock | Local time in both systems | Default |
