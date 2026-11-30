#!/bin/sh
# nixlab without installing Nix (docs: Getting Started).
#
#   curl -fsSLO https://raw.githubusercontent.com/thatbagu/nixlab/main/tools/nixlab.sh
#   sh nixlab.sh new myinfra && cd myinfra
#   sh ../nixlab.sh init
#   sh ../nixlab.sh install worker1 root@192.168.1.21
#
# Commands:
#   start              your first lab, step by step (a new repo, the USB stick,
#                      your machine found on the network, installed)
#   new <dir> [--format nix|toml|yaml]
#                      a new homelab repo, from nixlab's template; init then
#                      keeps its settings in vars.nix, vars.toml or vars.yaml
#   init, install, add-wg-user, new-app, render, update, wake ...
#                      your repo's tools (nix run .#<tool>), from its folder
#   sops <args>        edit secrets.yaml (sops secrets.yaml)
#   nix <args>         Nix itself, e.g. nix flake update nixlab
#   doctor             fetch what's needed and say how it would run
#
# How, without Nix installed (nothing system-wide, no root):
#   - Linux: Nix's official static build, one file in ~/.cache/nixlab, with
#     its store there too (Linux user namespaces map it to /nix/store).
#   - macOS: Nix needs Linux, so Lima (also in ~/.cache/nixlab) runs a small
#     Debian VM with Apple's built-in virtualization, and this same script
#     runs inside it, the Linux way. Your home folder is shared with it and
#     your ssh-agent forwarded: keys and files land where they would without
#     the VM.
#   - Nix already installed: it's used directly.
# Downloads are pinned and checked against their SHA-256.
set -eu

NIX_VERSION=2.35.7
LIMA_VERSION=2.3.0
CACHE="${NIXLAB_CACHE:-$HOME/.cache/nixlab}"
# Where the template comes from (new): the newest release (the release
# workflow keeps it current), another GitHub ref, or a local folder.
REF="${NIXLAB_REF:-v0.33.0}"
# nixlab's public binary cache: Helm charts and the like without building.
SUBSTITUTER="https://thatbagu0nixlab.cachix.org"
SUBSTITUTER_KEY="thatbagu0nixlab.cachix.org-1:lDn7Sh/5cH1piYt62BAPMT4cdVrvxvGdS4fy5+z1u3Q="

say() { printf 'nixlab: %s\n' "$*" >&2; }
die() { say "$*"; exit 1; }

usage() {
  sed -n '/^# Commands:/,/^#   doctor/p' "$0" 2>/dev/null | sed 's/^# \{0,1\}//' >&2 || true
  exit 2
}

sha256() {
  if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | cut -d' ' -f1
  else shasum -a 256 "$1" | cut -d' ' -f1; fi
}

# fetch <url> <file> <sha256>: download once, verify every time.
fetch() {
  if [ ! -f "$2" ]; then
    say "downloading $(basename "$2")"
    mkdir -p "$(dirname "$2")"
    curl -fL --progress-bar -o "$2.part" "$1"
    mv "$2.part" "$2"
  fi
  [ "$(sha256 "$2")" = "$3" ] || { rm -f "$2"; die "$(basename "$2") doesn't match its checksum; removed it, try again"; }
}

# --- new: the template, without Nix ----------------------------------------

new_repo() {
  format=nix dir=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --format) [ $# -ge 2 ] || die "--format needs nix, toml or yaml"; format=$2; shift ;;
      --format=*) format=${1#--format=} ;;
      -*) die "usage: sh nixlab.sh new <dir> [--format nix|toml|yaml]" ;;
      *) [ -z "$dir" ] || die "usage: sh nixlab.sh new <dir> [--format nix|toml|yaml]"; dir=$1 ;;
    esac
    shift
  done
  case "$format" in
    nix|toml|yaml) ;;
    yml) format=yaml ;;
    *) die "the format is nix, toml or yaml, not \"$format\"" ;;
  esac
  [ -n "$dir" ] || die "usage: sh nixlab.sh new <dir> [--format nix|toml|yaml]"
  set -- "$dir"
  [ ! -e "$1" ] || die "$1 already exists"
  mkdir -p "$1"
  if [ -n "${NIXLAB_TEMPLATE_DIR:-}" ]; then
    cp -R "$NIXLAB_TEMPLATE_DIR/." "$1/"
  else
    curl -fsSL "https://github.com/thatbagu/nixlab/archive/$REF.tar.gz" \
      | tar -xz -C "$1" --strip-components=2 "nixlab-${REF#v}/template" 2>/dev/null \
      || { rm -rf "$1"; die "couldn't download nixlab's template ($REF)"; }
    # From a release: the new repo uses that release (older templates
    # pointed at main).
    case "$REF" in
      v[0-9]*) sed -i.orig "s|github:thatbagu/nixlab[^\"]*\"|github:thatbagu/nixlab/$REF\"|" "$1/flake.nix" && rm -f "$1/flake.nix.orig" ;;
    esac
  fi
  # Nix only sees the files git knows about.
  if command -v git >/dev/null 2>&1; then
    ( cd "$1" && git init -q && git add -A )
  else
    say "no git here: run git init && git add -A in $1 before the next step"
  fi
  # init turns vars.nix into vars.toml or vars.yaml (it needs Nix, which
  # new doesn't): this note, outside git, tells sh nixlab.sh init which.
  if [ "$format" != nix ]; then
    echo "$format" > "$1/.nixlab-format"
  fi
  say "created $1: next, cd $1 and run: sh $0 init"
}

# --- Linux: static Nix, its store in ~/.cache/nixlab --------------------------

# Sets $nix (yours, or the static build, fetched once) and $store (empty
# with yours: its own store).
find_nix() {
  store=""
  if command -v nix >/dev/null 2>&1 && [ -z "${NIXLAB_STATIC:-}" ]; then
    nix=nix
    return
  fi
  case "$(uname -m)" in
    x86_64) build=353053468; sum=d7d4c1dcd1def2db8ae39f57eeae53d8df975336a82a81f479e95e762b35055c ;;
    aarch64|arm64) build=353053470; sum=21f3b70b0d6b71f0c75a6dfa6b75548020978737f1c6358935d49e1dc0f692b9 ;;
    *) die "unsupported CPU: $(uname -m)" ;;
  esac
  nix="$CACHE/nix-$NIX_VERSION-$(uname -m)"
  fetch "https://hydra.nixos.org/build/$build/download/1/nix" "$nix" "$sum"
  chmod +x "$nix"
  # Building and running programs from its store needs Linux user namespaces.
  if command -v unshare >/dev/null 2>&1 && ! unshare --user --map-root-user --mount true 2>/dev/null; then
    blocked
  fi
  store="local?root=$CACHE/store"
  # Tools that call `nix` by name find this one, with the same settings
  # (flakes, nixlab's binary cache).
  mkdir -p "$CACHE/bin" && ln -sf "$nix" "$CACHE/bin/nix"
  PATH="$CACHE/bin:$PATH"
  NIX_CONFIG="experimental-features = nix-command flakes
extra-substituters = $SUBSTITUTER
extra-trusted-public-keys = $SUBSTITUTER_KEY${NIX_CONFIG:+
$NIX_CONFIG}"
  export PATH NIX_CONFIG
}

# With the static build: a Nix daemon for this run, owning the store. The
# tools run inside the store's namespace and can't build there themselves;
# their `nix` asks the daemon, which builds outside it.
start_daemon() {
  [ -n "$store" ] || return 0
  NIX_DAEMON_SOCKET_PATH="$CACHE/daemon-$$.sock"
  NIX_REMOTE=daemon
  export NIX_DAEMON_SOCKET_PATH NIX_REMOTE
  "$nix" daemon --store "$store" --option trusted-users "$(id -un)" >"$CACHE/daemon.log" 2>&1 &
  daemon=$!
  trap 'kill "$daemon" 2>/dev/null; rm -f "$NIX_DAEMON_SOCKET_PATH"' EXIT
  i=0
  until [ -S "$NIX_DAEMON_SOCKET_PATH" ]; do
    i=$((i + 1)); [ $i -le 50 ] || die "the Nix daemon didn't start (see $CACHE/daemon.log)"
    sleep 0.2
  done
}

# A `result` the tool left (render's manifests) is full of links into the
# store, which only resolve inside its namespace: copy it out, from there,
# as plain files.
fix_result() {
  [ -n "$store" ] && [ -L result ] || return 0
  case "$(readlink result)" in /nix/store/*) ;; *) return 0 ;; esac
  rm -rf .result.tmp
  if nix_do shell nixpkgs#coreutils -c sh -c 'cp -RL result .result.tmp && chmod -R u+w .result.tmp'; then
    rm result && mv .result.tmp result
  else
    say "result points into $CACHE/store (couldn't copy it out)"
  fi
}

blocked() {
  say "this system doesn't let you create user namespaces, which Nix needs to run without installing."
  if [ "$(cat /proc/sys/kernel/apparmor_restrict_unprivileged_userns 2>/dev/null)" = 1 ]; then
    say "(Ubuntu 23.10+ blocks them by default.) Either:"
    say "  - allow them until the next reboot: sudo sysctl -w kernel.apparmor_restrict_unprivileged_userns=0"
  else
    say "Either:"
  fi
  say "  - or install Nix: https://nixos.org/download (then this script uses it)"
  exit 1
}

# nix_do <nix arguments>: runs Nix, with flakes and nixlab's binary cache
# (the static build: on its store, directly, to run programs from it).
nix_do() {
  set -- --extra-experimental-features "nix-command flakes" \
    --option extra-substituters "$SUBSTITUTER" \
    --option extra-trusted-public-keys "$SUBSTITUTER_KEY" "$@"
  if [ -n "$store" ]; then set -- --store "$store" "$@"; fi
  "$nix" "$@"
}

run_linux() {
  cmd=$1; shift
  case "$cmd" in
    new) new_repo "$@"; return ;;
    start) [ -n "${NIXLAB_IN_VM:-}" ] || start_lab ;;
  esac
  find_nix
  if [ "$cmd" = doctor ]; then
    say "using $nix${store:+ (its store: $CACHE/store)}: $(nix_do --version)"
    return
  fi
  start_daemon
  status=0
  case "$cmd" in
    nix) nix_do "$@" || status=$? ;;
    sops) nix_do run nixpkgs#sops -- "$@" || status=$? ;;
    *)
      if [ ! -f flake.nix ] || { [ ! -f vars.nix ] && [ ! -f vars.toml ] && [ ! -f vars.yaml ] && [ ! -f vars.yml ]; }; then
        die "run this from your homelab repo's folder (where vars.nix is), or: sh $0 new <dir>"
      fi
      # The format new was asked for (init: unless told otherwise).
      if [ "$cmd" = init ] && [ -f .nixlab-format ] && [ -z "${NIXLAB_FORMAT:-}" ]; then
        NIXLAB_FORMAT=$(cat .nixlab-format)
        export NIXLAB_FORMAT
      fi
      nix_do run ".#$cmd" -- "$@" || status=$?
      if [ "$cmd" = init ] && [ "$status" = 0 ]; then rm -f .nixlab-format; fi
      ;;
  esac
  fix_result
  exit "$status"
}

# --- start: your first lab ----------------------------------------------------
# The wizard is nixlab start (tools/start.nix), in the Linux world. This part
# does what only this computer can: the repo's folder, the USB stick, and on
# macOS your network and mDNS, which the Linux VM can't see.

ask() { printf '%s [%s] ' "$1" "$2" >&2; read -r reply </dev/tty || reply=; [ -n "$reply" ] || reply=$2; }

# lan_facts_macos: your network and router, for the wizard (the VM's own
# network is a private one).
lan_facts_macos() {
  route=$(route -n get default 2>/dev/null) || return 0
  iface=$(printf '%s\n' "$route" | awk '/interface:/ {print $2}')
  gw=$(printf '%s\n' "$route" | awk '/gateway:/ {print $2}')
  ip=$(ipconfig getifaddr "$iface" 2>/dev/null) || return 0
  mask=$(ipconfig getoption "$iface" subnet_mask 2>/dev/null) || return 0
  NIXLAB_LAN_GATEWAY=$gw
  NIXLAB_LAN_SUBNET=$(awk -v ip="$ip" -v m="$mask" '
    function band(a, b,   r, p) { r = 0; p = 1; while (a > 0 && b > 0) { if (a % 2 && b % 2) r += p; a = int(a / 2); b = int(b / 2); p *= 2 }; return r }
    function ones(x,   n) { n = 0; while (x > 0) { n += x % 2; x = int(x / 2) }; return n }
    BEGIN { split(ip, a, "."); split(m, b, "."); bits = 0
      for (i = 1; i <= 4; i++) { o[i] = band(a[i] + 0, b[i] + 0); bits += ones(b[i] + 0) }
      printf "%d.%d.%d.%d/%d\n", o[1], o[2], o[3], o[4], bits }')
  export NIXLAB_LAN_GATEWAY NIXLAB_LAN_SUBNET
}

# discover_macos <file>: machines running nixlab's installer (mDNS), as
# "host<TAB>address<TAB>arch" lines in <file>, refreshed until killed.
discover_macos() {
  while :; do
    browse=$(mktemp)
    dns-sd -B _nixlab-installer._tcp local. >"$browse" 2>/dev/null & p=$!
    sleep 3; kill "$p" 2>/dev/null
    : >"$1.new"
    sed -n 's/.* Add .*_nixlab-installer\._tcp\. *//p' "$browse" | sort -u | while IFS= read -r inst; do
      res=$(mktemp)
      dns-sd -L "$inst" _nixlab-installer._tcp local. >"$res" 2>/dev/null & q=$!
      sleep 2; kill "$q" 2>/dev/null
      host=$(sed -n 's/.*can be reached at \([^:]*\)\.:.*/\1/p' "$res" | head -n 1)
      arch=$(grep -o 'arch=[^ ]*' "$res" | head -n 1 | cut -d= -f2)
      addr=$(dscacheutil -q host -a name "$host" 2>/dev/null | awk '/ip_address:/ {print $2; exit}')
      [ -n "$addr" ] && printf '%s\t%s\t%s\n' "$host" "$addr" "${arch:-?}" >>"$1.new"
      rm -f "$res"
    done
    mv "$1.new" "$1"; rm -f "$browse"
    [ -z "${NIXLAB_DISCOVER_ONCE:-}" ] || return 0
    sleep 2
  done
}

# usb_disks: the USB disks, as "device<TAB>description" lines.
usb_disks() {
  if [ "$(uname -s)" = Darwin ]; then
    diskutil list external physical | awk '/^\/dev\/disk[0-9]+ \(external, physical\)/ {print $1}' | while read -r d; do
      info=$(diskutil info "$d")
      # An empty card reader slot: no size.
      printf '%s\n' "$info" | grep -q 'Disk Size: *0 B' && continue
      printf '%s\t%s\n' "$d" "$(printf '%s\n' "$info" | awk -F': *' '/Disk Size:/ {split($2, s, " ("); size = s[1]} /Media Name:/ {name = $2} END {print size ", " name}')"
    done
  else
    # Empty slots (a card reader without a card) report as 0-byte USB disks: skipped.
    lsblk -d -n -p -b -o PATH,SIZE,TRAN,MODEL | awk '$3 == "usb" && $2 > 0 {
      d = $1; size = sprintf("%.1f GB", $2 / 1e9); $1 = ""; $2 = ""; $3 = ""; sub(/^ +/, ""); print d "\t" size ", " $0 }'
  fi
}

# write_usb: nixlab's installer onto a USB stick, from this release.
write_usb() {
  ask "Write nixlab's installer to a USB stick now? (y/n)" y
  case "$reply" in y*|Y*) ;; *) return 0 ;; esac
  ask "For a PC (Intel or AMD: pc) or an ARM machine (arm)?" pc
  case "$reply" in a*|A*) iso=nixlab-installer-aarch64-linux.iso ;; *) iso=nixlab-installer-x86_64-linux.iso ;; esac
  base="https://github.com/thatbagu/nixlab/releases/download/$REF"
  file="$CACHE/$REF-$iso"
  if [ ! -f "$file" ]; then
    say "downloading $iso ($REF)"
    mkdir -p "$CACHE"
    curl -fL --progress-bar -o "$file.part" "$base/$iso" \
      || die "couldn't download $base/$iso (does $REF have an installer image yet?)"
    sum=$(curl -fsSL "$base/$iso.sha256" | cut -d' ' -f1) || die "couldn't download its checksum"
    [ "$(sha256 "$file.part")" = "$sum" ] || { rm -f "$file.part"; die "the download doesn't match its checksum; try again"; }
    mv "$file.part" "$file"
  fi
  disks=$(usb_disks)
  [ -n "$disks" ] || die "no USB stick found: plug one in and run this again"
  say "USB disks:"
  printf '%s\n' "$disks" | awk -F'\t' '{printf "    %s  %s\n", $1, $2}' >&2
  ask "Write to (ERASED):" "$(printf '%s\n' "$disks" | head -n 1 | cut -f1)"
  disk=$reply
  printf '%s\n' "$disks" | cut -f1 | grep -qx "$disk" || die "$disk isn't one of the USB disks above"
  ask "This erases $disk. Type its name again to go ahead:" ""
  [ "$reply" = "$disk" ] || die "stopped; nothing was written"
  say "writing (a few minutes; it asks for your password, for sudo)"
  if [ "$(uname -s)" = Darwin ]; then
    diskutil unmountDisk "$disk" >/dev/null
    sudo dd if="$file" of="$(printf '%s' "$disk" | sed 's#/dev/disk#/dev/rdisk#')" bs=4m
    diskutil eject "$disk" >/dev/null
  else
    sudo dd if="$file" of="$disk" bs=4M status=progress conv=fsync
  fi
  say "done: boot your machine from the stick (its boot menu: F12, F11, F8 or Esc on most PCs, F7 on Beelink, F10 on Intel NUCs)"
  NIXLAB_USB_WRITTEN=1
  export NIXLAB_USB_WRITTEN
}

# start_lab: the repo's folder, the stick, and (macOS) the network and mDNS,
# then the wizard.
start_lab() {
  if [ ! -f vars.nix ] && [ ! -f vars.toml ] && [ ! -f vars.yaml ]; then
    ask "A folder for your lab:" mylab
    [ -d "$reply" ] || new_repo "$reply"
    cd "$reply" || die "can't open $reply"
  fi
  if [ "$(uname -s)" = Darwin ]; then lan_facts_macos; fi
  write_usb
  if [ "$(uname -s)" = Darwin ]; then
    NIXLAB_DISCOVERED_FILE="$CACHE/discovered"
    mkdir -p "$CACHE"; : >"$NIXLAB_DISCOVERED_FILE"
    export NIXLAB_DISCOVERED_FILE
    discover_macos "$NIXLAB_DISCOVERED_FILE" & discovery=$!
    trap 'kill "$discovery" 2>/dev/null' EXIT INT TERM
  fi
}

# --- macOS: a Lima VM, running this script the Linux way --------------------

run_macos() {
  case "$1" in
    new) shift; new_repo "$@"; exit 0 ;;
    start) start_lab ;;
  esac
  case "$(uname -m)" in
    arm64) arch=arm64; sum=b7af444bd8f91d3c307477e562f2cf3bd7595d62b9429185e4fa841563578cfc ;;
    x86_64) arch=x86_64; sum=d58bc7d6b8158d638720d8c8fdb17eb58527dfead6a29a5b60f48a35ee4a65a6 ;;
    *) die "unsupported CPU: $(uname -m)" ;;
  esac
  lima="$CACHE/lima-$LIMA_VERSION"
  tarball="$CACHE/lima-$LIMA_VERSION-Darwin-$arch.tar.gz"
  fetch "https://github.com/lima-vm/lima/releases/download/v$LIMA_VERSION/lima-$LIMA_VERSION-Darwin-$arch.tar.gz" "$tarball" "$sum"
  if [ ! -x "$lima/bin/limactl" ]; then
    mkdir -p "$lima" && tar -xzf "$tarball" -C "$lima"
  fi
  limactl="$lima/bin/limactl"
  LIMA_HOME="$CACHE/lima-vms"
  export LIMA_HOME

  if [ "$1" = doctor ]; then
    say "would run the commands in a Lima VM ($("$limactl" --version)), its data in $LIMA_HOME"
    exit 0
  fi
  case "$PWD/" in "$HOME"/*) ;; *) die "run this from inside your home folder (what the VM can see): $PWD isn't" ;; esac
  # This script, where the VM can read it.
  self="$CACHE/nixlab.sh"
  [ "$0" -ef "$self" ] 2>/dev/null || cp "$0" "$self"

  if ! "$limactl" list -q 2>/dev/null | grep -qx nixlab; then
    say "creating the VM (once: downloads a small Debian image)"
    "$limactl" create --name nixlab --tty=false --vm-type vz --cpus 4 --memory 4 --disk 30 \
      --set '.mounts = [{"location": "~", "writable": true}] | .ssh.forwardAgent = true' \
      template://debian-13 >/dev/null
  fi
  case "$("$limactl" list --format '{{.Status}}' nixlab)" in
    Running) ;;
    *) say "starting the VM"; "$limactl" start --tty=false nixlab >/dev/null ;;
  esac

  # Inside: your home (and so your keys) as HOME; Nix and its store on the
  # VM's own disk (macOS' file system can't hold a Nix store).
  # (Not exec: start's discovery loop stops when this does.)
  "$limactl" shell --workdir "$PWD" nixlab \
    env HOME="$HOME" NIXLAB_CACHE=/var/tmp/nixlab XDG_CACHE_HOME=/var/tmp/nixlab/xdg \
    SOPS_AGE_KEY_FILE="${SOPS_AGE_KEY_FILE:-$HOME/.config/sops/age/keys.txt}" \
    NIXLAB_IN_VM=1 NIXLAB_LAN_SUBNET="${NIXLAB_LAN_SUBNET:-}" NIXLAB_LAN_GATEWAY="${NIXLAB_LAN_GATEWAY:-}" \
    NIXLAB_DISCOVERED_FILE="${NIXLAB_DISCOVERED_FILE:-}" NIXLAB_USB_WRITTEN="${NIXLAB_USB_WRITTEN:-}" \
    sh "$self" "$@"
  exit $?
}

# --- main ----------------------------------------------------------------------

[ $# -ge 1 ] || usage
case "$1" in -h|--help|help) usage ;; esac

# For CI: start's pieces that run on this computer, one at a time.
case "$1" in
  _lan-facts) lan_facts_macos; echo "NIXLAB_LAN_SUBNET=${NIXLAB_LAN_SUBNET:-}"; echo "NIXLAB_LAN_GATEWAY=${NIXLAB_LAN_GATEWAY:-}"; exit 0 ;;
  _discover) NIXLAB_DISCOVER_ONCE=1 discover_macos "$2"; exit 0 ;;
  _usb-disks) usb_disks; exit 0 ;;
esac

if [ "$(uname -s)" = Darwin ]; then
  run_macos "$@"
fi
run_linux "$@"
