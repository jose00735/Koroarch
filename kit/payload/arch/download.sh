# shellcheck shell=bash
# Downloads that survive slow or broken connections.
# Every package goes to the Arch partition itself, half-finished files included, so nothing is lost by a
# dropped connection, a restart or a power cut.

TTY=${KORO_TTY:-/dev/tty}
STALL_SECONDS=${STALL_SECONDS:-60}      # give up on a server after this long below 1 KB/s
JOBS=${JOBS:-3}
STOPPED=75                              # exit code: the user chose to stop, everything is saved

human() { awk -v b="${1:-0}" 'BEGIN{ if (b >= 1073741824) printf "%.1f GB", b/1073741824; else printf "%.0f MB", b/1048576 }'; }

banner() { printf '\n\033[1;33m===================================================================\n'; printf ' %s\n' "$@"; printf '===================================================================\033[0m\n'; }

# ask KEYS DEFAULT SECONDS   Sets REPLY_KEY. With an empty DEFAULT it waits for ever.
ask() {
  local keys=$1 def=$2 secs=$3 k
  while true; do
    k=
    if [ -n "$def" ]; then read -r -n1 -t "$secs" k < "$TTY" || { REPLY_KEY=$def; return 0; }
    else read -r -n1 k < "$TTY" || { sleep 1; continue; }; fi
    k=${k^^}; [ -n "$k" ] || k=$def
    if [ -n "$k" ] && [[ $keys == *"$k"* ]]; then REPLY_KEY=$k; echo; return 0; fi
  done
}

# Shown whenever the internet stalls. Returns to continue, or leaves the installer with everything saved.
offer_continue() { # what stopped, what is saved
  while true; do
    banner "STOPPED WHILE $1" "The internet connection was too slow or went away." "" "$2" "" \
      "[C]  Continue from here" "[W]  Connect to another Wi-Fi network" "[S]  Stop for now and restart (you can continue on another day)"
    ask CWS '' 0
    case $REPLY_KEY in
      C) echo "Continuing..."; return 0 ;;
      W) change_wifi || true ;;
      S) exit "$STOPPED" ;;
    esac
  done
}

change_wifi() {
  local dev name pass
  rfkill unblock wifi 2>/dev/null || true; systemctl start iwd 2>/dev/null || true; sleep 2
  dev=$(for d in /sys/class/net/*/wireless; do [ -e "$d" ] && basename "$(dirname "$d")"; done | head -1 || true)
  [ -n "$dev" ] || { echo "No Wi-Fi adapter was found. Use a network cable."; return 1; }
  iwctl station "$dev" scan 2>/dev/null || true; sleep 4; iwctl station "$dev" get-networks || true
  read -r -p "Wi-Fi name: " name < "$TTY"; read -r -s -p "Password (not shown): " pass < "$TTY"; echo
  iwctl ${pass:+--passphrase "$pass"} station "$dev" connect "$name" && echo "Connected to $name."
}

# net_step "DOING SOMETHING" command...   Retries by itself first, then asks.
net_step() {
  local what=$1 i; shift
  while true; do
    for i in 1 2 3; do "$@" && return 0; echo "Attempt $i of 3 did not work."; sleep $((i * ${RETRY_WAIT:-5})); done
    offer_continue "$what" "Everything done so far is saved."
  done
}

fsize() { stat -c %s "$1" 2>/dev/null || echo 0; }

# One package. Exit 255 makes xargs stop starting new ones when the network itself is the problem.
fetch_one() { # size repo url
  local size=$1 repo=$2 url=$3 file part fin have m rc net=0
  file=${url##*/}
  part="${PARTS:?}/${file:?}.part"; fin="${CACHE:?}/${file:?}"
  [ -e "$PARTS/STALLED" ] && return 255
  [ "$(fsize "$fin")" = "$size" ] && return 0
  while read -r m; do
    m=${m//\$repo/$repo}; m=${m//\$arch/x86_64}
    have=$(fsize "$part")
    if [ "$have" -gt "$size" ]; then : > "$part"; have=0; fi
    if [ "$have" -lt "$size" ]; then
      rc=0
      curl -sfL --connect-timeout 20 --speed-limit 1024 --speed-time "$STALL_SECONDS" -C - -o "$part" "$m/$file" || rc=$?
      case $rc in
        0 | 22) ;;              # 22: this server does not have the file, try the next one
        33) : > "$part" ;;      # this server cannot resume: start this one file again
        *) net=1 ;;
      esac
      have=$(fsize "$part")
    fi
    if [ "$have" = "$size" ]; then
      [ -s "$fin.sig" ] || curl -sfL -m 30 -o "$part.sig" "$m/$file.sig" && [ -s "$part.sig" ] && mv -f "$part.sig" "$fin.sig"
      mv -f "$part" "$fin"
      return 0
    fi
  done < "$PARTS/MIRRORS"
  if [ $net = 1 ]; then touch "$PARTS/STALLED"; return 255; fi
  return 0   # on no server: the package lists are out of date, which the caller handles
}

# Keeps what version 0.1 or an interrupted pacman left behind. Sizes are checked again before use.
harvest_cache() {
  local f name
  for f in "${CACHE:?}"/download-*/*.pkg.tar.* "${CACHE:?}"/*.part; do
    [ -f "$f" ] || continue
    name=${f##*/}; name=${name%.part}
    case $name in *.sig) continue ;; esac
    mv -f "$f" "${PARTS:?}/$name.part"
  done
}

# Prints: finished packages, all packages, bytes here, bytes in total
saved_text() {
  { find "${CACHE:?}" -maxdepth 1 -name '*.pkg.tar.*' ! -name '*.sig' -printf 'c %s %f\n'
    find "${PARTS:?}" -maxdepth 1 -name '*.part' -printf 'p %s %f\n'
    sed 's/^/L /' "$1"; } | awk '
    $1=="c" { c[$3]=$2 } $1=="p" { sub(/\.part$/,"",$3); p[$3]=$2 }
    $1=="L" { n++; t+=$2; f=$4; sub(/.*\//,"",f); if (c[f]==$2) { d++; b+=$2 } else b+=p[f] }
    END { printf "%d %d %.0f %.0f\n", d, n, b, t }'
}

# fetch_all <install root> packages...   Downloads everything the packages need into the target's cache.
fetch_all() {
  local root=${1:?} list d n b t pid misses=0; shift
  CACHE=$root/var/cache/pacman/pkg; PARTS=$root/var/cache/pacman/koroarch-parts
  export CACHE PARTS STALL_SECONDS; export -f fetch_one fsize
  mkdir -p "$CACHE" "$PARTS" "$root/var/lib/pacman"; list=$PARTS/LIST
  harvest_cache
  { sed -n 's/^Server *= *//p' /etc/pacman.d/mirrorlist | head -4
    # shellcheck disable=SC2016
    echo "${FALLBACK_MIRROR:-https://geo.mirror.pkgbuild.com/\$repo/os/\$arch}"; } | awk '!seen[$0]++' > "$PARTS/MIRRORS"
  while true; do
    rm -f "${PARTS:?}/STALLED" "${root:?}/var/lib/pacman/db.lck"
    net_step "GETTING THE PACKAGE LISTS" pacman -r "$root" -Sy --noconfirm --disable-download-timeout
    # With an empty cache folder pacman reports full sizes instead of what is left.
    mkdir -p /tmp/koroarch-empty
    pacman -r "$root" --cachedir /tmp/koroarch-empty -Sp --noconfirm --print-format '%s %r %l' "$@" | grep -E '^[0-9]+ [^ ]+ .*\.pkg\.tar\.' > "$list" || true
    [ -s "$list" ] || { echo "pacman could not work out the list of packages."; return 1; }
    read -r d n b t < <(saved_text "$list")
    [ "$d" = "$n" ] && break
    echo "Downloading $((n - d)) of $n packages. Already here: $(human "$b") of $(human "$t")."
    # shellcheck disable=SC2016
    xargs -P "$JOBS" -L 1 bash -c 'fetch_one "$@"' _ < "$list" 2>/dev/null &
    pid=$!
    while kill -0 $pid 2>/dev/null; do
      sleep "${TICK:-3}"; read -r d n b t < <(saved_text "$list")
      printf '\r  %d of %d packages, %s of %s   ' "$d" "$n" "$(human "$b")" "$(human "$t")" > "${PROGRESS_TO:-$TTY}"
    done
    wait $pid || true
    read -r d n b t < <(saved_text "$list")
    printf '\nSaved: %d of %d packages, %s of %s.\n' "$d" "$n" "$(human "$b")" "$(human "$t")"
    if [ -e "$PARTS/STALLED" ]; then
      sync
      offer_continue "DOWNLOADING ARCH" "Saved on this disk: $d of $n packages, $(human "$b") of $(human "$t")."
    elif [ "$d" != "$n" ]; then
      misses=$((misses + 1))
      [ $misses -lt 3 ] || { echo "Some packages are on no server right now; pacman will look for them itself."; break; }
      echo "Some packages changed meanwhile. Refreshing the lists."
    fi
  done
  sync
}
