#!/usr/bin/env bash
# Koroarch, stage 4: apps and looks. Nothing here can stop the system from starting.
set -uo pipefail
cd "$(dirname "$(readlink -f "$0")")" || exit 1
# During an upgrade the settings come from upgrade.sh's saved file; there are no passwords in it.
# shellcheck source=/dev/null
FRESH=0
if [ -s ./answers.env ]; then source ./answers.env; FRESH=1; else source /etc/koroarch/answers.env; fi
# Give up on a stalled git transfer after a minute instead of hanging.
export GIT_HTTP_LOW_SPEED_LIMIT=1000 GIT_HTTP_LOW_SPEED_TIME=60
export HOME=/root
FAILED=()
# try "name" already_there_check install_command...   Skips what is already installed.
try() {
  local name=$1 check=$2; shift 2
  if $check; then echo "--> $name: already there"; return; fi
  echo "--> $name"
  "$@" || { sleep 5; echo "Trying $name once more"; "$@"; } || { FAILED+=("$name"); echo "WARNING: $name failed"; }
}
asuser() { runuser -u "$USER_NAME" -- env HOME="/home/$USER_NAME" USER="$USER_NAME" LOGNAME="$USER_NAME" PATH="/home/$USER_NAME/.local/bin:/usr/local/bin:/usr/bin" "$@"; }
# Source files are kept until everything is installed, and makepkg resumes half-finished ones.
b() { runuser -u builder -- env HOME=/var/lib/builder SRCDEST=/var/lib/builder/sources GIT_HTTP_LOW_SPEED_LIMIT=1000 GIT_HTTP_LOW_SPEED_TIME=60 "$@"; }
HOMEDIR=/home/$USER_NAME

aur() { # builds an AUR package as an unprivileged user, then installs it
  local pkg=$1 dir=/var/lib/builder/aur deps
  rm -rf "${dir:?}/${pkg:?}"; b mkdir -p "$dir" /var/lib/builder/sources
  b git clone -q --depth 1 "https://aur.archlinux.org/$pkg.git" "$dir/$pkg" || return 1
  mapfile -t deps < <(cd "$dir/$pkg" && b makepkg --printsrcinfo | awk -F' = ' '/^\t(make)?depends = /{sub(/[<>=].*/,"",$2); print $2}' | sort -u)
  [ ${#deps[@]} -eq 0 ] || pacman -S --needed --noconfirm --asdeps "${deps[@]}" || return 1
  (cd "$dir/$pkg" && b makepkg -f --noconfirm) || return 1
  mapfile -t built < <(cd "$dir/$pkg" && b makepkg --packagelist | grep -v -- '-debug-')
  pacman -U --noconfirm "${built[@]}"
}
claude_code() { asuser bash -c 'cd ~ && curl -fsSL https://claude.ai/install.sh | bash'; }
claude_web() {
  cat > /usr/share/applications/claude-web.desktop <<'D'
[Desktop Entry]
Type=Application
Name=Claude (web)
Comment=claude.ai in its own window
Exec=brave --app=https://claude.ai
Icon=internet-chat
Categories=Network;Utility;
D
}
mac_look() ( # a subshell, so the working directory is restored
  d=/var/tmp/koroarch-looks; mkdir -p "$d"; cd "$d" || return 1
  for r in WhiteSur-kde WhiteSur-icon-theme WhiteSur-cursors WhiteSur-gtk-theme; do
    # .complete marks a finished copy, so a retry only fetches what is missing.
    [ -e "$r/.complete" ] && continue
    rm -rf "${d:?}/${r:?}"
    git clone -q --depth 1 "https://github.com/vinceliuice/$r" && touch "$r/.complete" || return 1
  done
  install -d /usr/share/backgrounds/koroarch
  for r in Sonoma-dark Monterey-dark; do
    curl -sfL --speed-limit 1000 --speed-time 60 -o "$r.jpg" "https://raw.githubusercontent.com/vinceliuice/WhiteSur-wallpapers/main/4k/$r.jpg" && cp "$r.jpg" /usr/share/backgrounds/koroarch/ || return 1
  done
  (cd WhiteSur-kde && bash ./install.sh) || return 1
  (cd WhiteSur-kde/sddm && bash ./install.sh) || true
  (cd WhiteSur-icon-theme && bash ./install.sh -a) || return 1
  (cd WhiteSur-cursors && bash ./install.sh) || return 1
  (cd WhiteSur-gtk-theme && asuser bash -c "cp -r '$PWD' /tmp/wsgtk && cd /tmp/wsgtk && ./install.sh -c dark -l && rm -rf /tmp/wsgtk") || true
  rm -rf "${d:?}"
)
# KoroUITalgias, an optional module with a repository of its own: skins for the whole desktop and a program to switch
# them. It is fetched from there and its package is built on this PC, because its artwork may not be redistributed.
KOROUI_REPO=jose00735/KoroUITalgias
KOROUI_DIR=/var/lib/builder/korouitalgias
KOROUI_SKIN=/usr/share/korouitalgias/skins/cupertino-surf
koroui() (
  pacman -S --needed --noconfirm python imagemagick librsvg base-devel git curl konsole vlc kscreenlocker || return 1
  # A second try goes on with what was already downloaded
  if [ -d "$KOROUI_DIR/.git" ]; then b git -C "$KOROUI_DIR" fetch -q --depth 1 origin main && b git -C "$KOROUI_DIR" reset -q --hard origin/main || return 1
  else rm -rf "$KOROUI_DIR"; b git clone -q --depth 1 -b main "https://github.com/$KOROUI_REPO.git" "$KOROUI_DIR" || return 1; fi
  rm -f "$KOROUI_DIR"/packaging/arch/*.pkg.tar.*
  b env TMPDIR=/var/tmp "$KOROUI_DIR/make-arch-package.sh" || return 1
  if has_pkg cupertino-surf && ! has_pkg korouitalgias; then pacman -Rdd --noconfirm cupertino-surf || return 1; fi # its old name
  pacman -U --noconfirm "$KOROUI_DIR"/packaging/arch/korouitalgias-*.pkg.tar.* || return 1
  # Only a new installation gets the login screen; an upgrade leaves the looks you chose
  if [ "$FRESH" = 1 ]; then "$KOROUI_SKIN/tools/login.sh" install || return 1; fi
)
koroui_apps() { "$KOROUI_SKIN/tools/apps-root.sh" builder; }
user_files() {
  cp -r skel/. "$HOMEDIR/"
  install -Dm755 bin-user/koroarch-look "$HOMEDIR/.local/bin/koroarch-look"
  sed -i "s/@XKB@/$XKB_LAYOUT/" "$HOMEDIR/.config/kxkbrc"
  # shellcheck disable=SC2016
  grep -q '.local/bin' "$HOMEDIR/.bashrc" 2>/dev/null || echo 'export PATH="$HOME/.local/bin:$PATH"' >> "$HOMEDIR/.bashrc"
  [ "$QUAKE" = yakuake ] || rm -f "$HOMEDIR/.config/autostart/org.kde.yakuake.desktop"
  chown -R "$USER_NAME:$USER_NAME" "$HOMEDIR"
}
default_browser() { asuser xdg-settings set default-web-browser brave-browser.desktop || true; }

has_look()    { [ -d /usr/share/plasma/look-and-feel/com.github.vinceliuice.WhiteSur-dark ] && [ -d /usr/share/icons/WhiteSur-dark ] && [ -d /usr/share/icons/WhiteSur-cursors ]; }
has_koroui() { # the newest version; without an answer from the network, any version will do
  local new; has_pkg korouitalgias || return 1
  new=$(curl -sf -m 20 "https://raw.githubusercontent.com/$KOROUI_REPO/main/packaging/arch/PKGBUILD" | sed -n 's/^pkgver=//p')
  [ -z "$new" ] || [ "$(pacman -Q korouitalgias | sed 's/.* //; s/-[^-]*$//')" = "$new" ]
}
has_koroui_apps() { ! has_pkg korouitalgias || (cd / && b "$KOROUI_SKIN/tools/apps.sh" --check); }
has_files()   { [ -x "$HOMEDIR/.local/bin/koroarch-look" ]; }
has_pkg()     { pacman -Q "$1" >/dev/null 2>&1; }
has_brave()   { has_pkg brave-bin; }
has_yay()     { has_pkg yay; }
has_code()    { [ -x "$HOMEDIR/.local/bin/claude" ]; }
has_desktop() { has_pkg claude-desktop-anthropic; }
has_web()     { [ -s /usr/share/applications/claude-web.desktop ]; }

try "macOS look"            has_look  mac_look
try "Personal settings"     has_files user_files
[ "${KOROUI:-0}" = 1 ]    && try "KoroUITalgias"      has_koroui  koroui
try "Brave browser"         has_brave aur brave-bin && default_browser
try "yay (AUR helper)"      has_yay   aur yay
[ "$CLAUDE_CODE" = 1 ]    && try "Claude Code"        has_code    claude_code
[ "$CLAUDE_DESKTOP" = 1 ] && try "Claude desktop app" has_desktop claude-desktop-update
[ "$CLAUDE_WEB" = 1 ]     && try "Claude web app"     has_web     claude_web
# Last, because compiling takes the longest
[ "${KOROUI:-0}" = 1 ]    && try "KoroUITalgias apps" has_koroui_apps koroui_apps
note="$HOMEDIR/Koroarch - not installed.txt"
install -d /var/lib/koroarch
if [ ${#FAILED[@]} -gt 0 ]; then
  printf '%s\n' "${FAILED[@]}" | tee "$note" > /var/lib/koroarch/missing
  echo "Run in a terminal: sudo koroarch-upgrade" >> "$note"
  chown "$USER_NAME:" "$note"
  echo "Not installed: ${FAILED[*]}"
  exit 10
fi
rm -f "$note" /var/lib/koroarch/missing
rm -rf /var/lib/builder/aur /var/lib/builder/sources /var/lib/builder/korouitalgias
exit 0
