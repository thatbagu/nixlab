#!/bin/sh
# nixlab without installing Nix (docs: Getting Started).
#
#   curl -fsSLO https://raw.githubusercontent.com/nixlab-sh/nixlab/main/tools/nixlab.sh
#   sh nixlab.sh new myinfra && cd myinfra
#   sh ../nixlab.sh init
#   sh ../nixlab.sh install worker1 root@192.168.1.21
#
# Commands:
#   try                a whole lab, locally: no hardware, no GitHub, no disk
#                      wipe, a tour of what it's like (docs: Try it)
#   start              your first lab, step by step (a new repo, how your
#                      machine starts the installer, found on the network, installed)
#   new <dir>          a new homelab repo, from nixlab's template
#   init, install, add-wg-user, new-app, render, update, wake ...
#                      your repo's tools (nix run .#<tool>), from anywhere in it
#   sops <args>        SOPS itself (values: nixlab secrets list | set | get)
#   nix <args>         Nix itself, e.g. nix flake update nixlab
#   doctor             fetch what's needed, say how it runs, then nixlab doctor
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
REF="${NIXLAB_REF:-v0.41.0}"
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
  if [ $# -lt 1 ] || [ -z "$1" ] || [ "${1#-}" != "$1" ]; then die "usage: sh nixlab.sh new <dir>"; fi
  [ ! -e "$1" ] || die "$1 already exists"
  mkdir -p "$1"
  if [ -n "${NIXLAB_TEMPLATE_DIR:-}" ]; then
    cp -R "$NIXLAB_TEMPLATE_DIR/." "$1/"
  else
    curl -fsSL "https://github.com/nixlab-sh/nixlab/archive/$REF.tar.gz" \
      | tar -xz -C "$1" --strip-components=2 "nixlab-${REF#v}/template" 2>/dev/null \
      || { rm -rf "$1"; die "couldn't download nixlab's template ($REF)"; }
  fi
  # Nix only sees the files git knows about.
  if command -v git >/dev/null 2>&1; then
    ( cd "$1" && git init -q && git add -A )
  else
    say "no git here: run git init && git add -A in $1 before the next step"
  fi
  # Called from start (a second argument, under-start): start continues by
  # itself, so it only needs to say the folder is there, not what to run next.
  if [ "${2:-}" = under-start ]; then
    say "Created $1."
  else
    say "created $1: next, cd $1 and run: sh $0 init"
  fi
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

# try_kvm_check: /dev/kvm, before downloading anything (nix run .#try
# checks again, but failing here is instant). macOS: tools/install/try.nix
# checks once inside the Lima VM instead (run_macos).
try_kvm_check() {
  [ -e /dev/kvm ] || {
    say "no /dev/kvm here: nixlab try needs KVM for a VM fast enough to try."
    say "(nested virtualization off in a BIOS/hypervisor setting, or this is itself a VM without it passed through.)"
    say "the downloadable demo image (no KVM needed) is planned, not out yet."
    exit 1
  }
  [ -r /dev/kvm ] && [ -w /dev/kvm ] || {
    say "/dev/kvm is there but you can't use it. Add yourself to its group and log in again:"
    say "  sudo usermod -aG kvm \$(whoami)"
    exit 1
  }
}

run_linux() {
  cmd=$1; shift
  case "$cmd" in
    new) new_repo "$@"; return ;;
    start) [ -n "${NIXLAB_IN_VM:-}" ] || start_lab ;;
    try) try_kvm_check ;;
  esac
  find_nix
  # doctor: how this runs, then your repo's own doctor (nixlab doctor).
  if [ "$cmd" = doctor ]; then
    say "using $nix${store:+ (its store: $CACHE/store)}: $(nix_do --version)"
    repo_root >/dev/null || { say "(in your homelab repo's folder, this also runs nixlab doctor)"; return; }
  fi
  start_daemon
  status=0
  case "$cmd" in
    nix) nix_do "$@" || status=$? ;;
    sops) nix_do run nixpkgs#sops -- "$@" || status=$? ;;
    # nixlab's own flake (not a homelab repo): NIXLAB_TEMPLATE_DIR's
    # convention, reused here as NIXLAB_REPO_DIR, for developing nixlab itself.
    try) nix_do run "${NIXLAB_REPO_DIR:-github:nixlab-sh/nixlab/$REF}#try" -- "$@" || status=$? ;;
    *)
      root=$(repo_root) || die "run this in your homelab repo's folder (where vars.nix is), or: sh $0 new <dir>"
      # (From where you are: the tools find the repo's root themselves.)
      flake=$root; [ "$root" != "$PWD" ] || flake=.
      nix_do run "$flake#$cmd" -- "$@" || status=$?
      cd "$root"
      ;;
  esac
  fix_result
  exit "$status"
}

# repo_root: your homelab repo's folder, this one or the first one up with
# flake.nix and vars.nix.
repo_root() {
  d=$PWD
  while [ ! -f "$d/flake.nix" ] || [ ! -f "$d/vars.nix" ]; do
    [ "$d" != / ] || return 1
    d=$(dirname "$d")
  done
  printf '%s\n' "$d"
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

# netboot_here: whether "network boot, from this computer" could work.
# netboot (tools/install/netboot.nix) serves DHCP/TFTP on your real network;
# on macOS this script's Nix runs inside a small VM with its own private
# network (lan_facts_macos), which can't reach your other machines.
netboot_here() { [ "$(uname -s)" != Darwin ]; }

# choose_start: how your first machine will start nixlab's installer, asked
# before anything is downloaded. Sets NIXLAB_BOOT_METHOD to usb, netboot,
# ssh or later. NIXLAB_BOOT_CHOICE answers it ahead (tests, scripts).
choose_start() {
  say "How will your machine start nixlab's installer?"
  printf '  1) a USB stick (default)\n' >&2
  if netboot_here; then
    printf '  2) network boot, from this computer (Linux here; not from this Mac)\n' >&2
    printf '  3) it already runs Linux, with SSH: install over the network, no installer needed\n' >&2
    printf '  4) write the stick later: keep the installer, and say where\n' >&2
  else
    printf '  2) it already runs Linux, with SSH: install over the network, no installer needed\n' >&2
    printf '  3) write the stick later: keep the installer, and say where\n' >&2
  fi
  if [ -n "${NIXLAB_BOOT_CHOICE:-}" ]; then reply=$NIXLAB_BOOT_CHOICE
  else ask "Choice:" 1
  fi
  if netboot_here; then
    case "$reply" in
      2) method=netboot ;;
      3) method=ssh ;;
      4) method=later ;;
      *) method=usb ;;
    esac
  else
    case "$reply" in
      2) method=ssh ;;
      3) method=later ;;
      *) method=usb ;;
    esac
  fi
  NIXLAB_BOOT_METHOD=$method
  export NIXLAB_BOOT_METHOD
}

# fetch_iso: nixlab's installer for this release, cached at $file (set by
# this function).
fetch_iso() {
  ask "For a PC (Intel or AMD: pc) or an ARM machine (arm)?" pc
  case "$reply" in a*|A*) iso=nixlab-installer-aarch64-linux.iso ;; *) iso=nixlab-installer-x86_64-linux.iso ;; esac
  base="https://github.com/nixlab-sh/nixlab/releases/download/$REF"
  file="$CACHE/$REF-$iso"
  if [ ! -f "$file" ]; then
    sum=$(curl -fsSL "$base/$iso.sha256" | cut -d' ' -f1)
    [ -n "$sum" ] || die "couldn't download $base/$iso.sha256 (does $REF have an installer image yet?)"
    fetch "$base/$iso" "$file" "$sum"
  fi
}

# later_hint: $file (fetch_iso's) is cached; how to write it when you're
# ready. Leaves NIXLAB_BOOT_METHOD at "later" for the wizard.
later_hint() {
  say "The installer is cached at $file."
  say "Write it later: sudo dd if=$file of=/dev/<your stick> bs=4M (or a tool like balenaEtcher)."
  NIXLAB_ISO_PATH=$file
  NIXLAB_BOOT_METHOD=later
  export NIXLAB_ISO_PATH NIXLAB_BOOT_METHOD
}

# wait_for_usb: usb_disks, re-checked every few seconds for about two
# minutes, or until you press Enter to give up early. Never dies: prints
# the disks found (empty if you gave up or it timed out).
wait_for_usb() {
  disks=$(usb_disks)
  tries=24
  while [ -z "$disks" ] && [ "$tries" -gt 0 ]; do
    printf '   Plug in a USB stick. Waiting... (press Enter to choose another way) \r' >&2
    # shellcheck disable=SC3045 # -t: dash, busybox ash and bash all support it.
    if { read -r -t 5 _ </dev/tty; } 2>/dev/null; then break; fi
    tries=$((tries - 1))
    disks=$(usb_disks)
  done
  printf '\n' >&2
  printf '%s' "$disks"
}

# write_to_disk: $file (fetch_iso's) onto one of $disks (wait_for_usb's or
# usb_disks'), confirmed first. Falls back to later_hint if you back out.
write_to_disk() {
  say "USB disks:"
  printf '%s\n' "$disks" | awk -F'\t' '{printf "    %s  %s\n", $1, $2}' >&2
  ask "Write to (ERASED):" "$(printf '%s\n' "$disks" | head -n 1 | cut -f1)"
  disk=$reply
  printf '%s\n' "$disks" | cut -f1 | grep -qx "$disk" || die "$disk isn't one of the USB disks above"
  ask "This erases $disk. Type its name again to go ahead:" ""
  if [ "$reply" != "$disk" ]; then
    say "Stopped; nothing was written. Writing it later instead."
    later_hint
    return 0
  fi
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

# start_lab: the repo's folder, how the machine starts the installer, and
# (macOS) the network and mDNS, then the wizard. Never dies: whatever you
# choose, it hands off to the wizard (nixlab start, tools/install/start.nix).
start_lab() {
  if [ ! -f vars.nix ]; then
    ask "A folder for your lab:" mylab
    [ -d "$reply" ] || new_repo "$reply" under-start
    cd "$reply" || die "can't open $reply"
  fi
  if [ "$(uname -s)" = Darwin ]; then lan_facts_macos; fi
  choose_start
  case "$NIXLAB_BOOT_METHOD" in
    usb)
      fetch_iso
      disks=$(usb_disks)
      [ -n "$disks" ] || disks=$(wait_for_usb)
      if [ -n "$disks" ]; then write_to_disk
      else
        say "No USB stick turned up. Writing it later instead."
        later_hint
      fi
      ;;
    later) fetch_iso; later_hint ;;
    netboot)
      say "Run this, from another terminal, in $PWD: sh $0 netboot"
      say "Then boot the machine from the network."
      ;;
    ssh) say "Once it's reachable over SSH, the wizard says how to install it." ;;
  esac
  if [ "$(uname -s)" = Darwin ]; then
    NIXLAB_DISCOVERED_FILE="$CACHE/discovered"
    mkdir -p "$CACHE"; : >"$NIXLAB_DISCOVERED_FILE"
    export NIXLAB_DISCOVERED_FILE
    discover_macos "$NIXLAB_DISCOVERED_FILE" & discovery=$!
    trap 'kill "$discovery" 2>/dev/null' EXIT INT TERM
  fi
}

# --- macOS: a Lima VM, running this script the Linux way --------------------

# try_nested_virt_check (macOS): nixlab try's own VM, inside Lima's VM,
# needs nested virtualization for KVM-equivalent acceleration. Lima's vz
# driver supports it (nestedVirtualization in its config) only with
# macOS 15+ and an Apple M3 or newer chip (lima-vm.io docs). Sets $nested
# to 1 when it's there; always says which, plainly.
try_nested_virt_check() {
  nested=0
  os_major=$(sw_vers -productVersion 2>/dev/null | cut -d. -f1)
  chip=$(sysctl -n machdep.cpu.brand_string 2>/dev/null)
  chip_gen=$(printf '%s' "$chip" | sed -n 's/.*Apple M\([0-9][0-9]*\).*/\1/p')
  if [ "${os_major:-0}" -ge 15 ] 2>/dev/null && [ "${chip_gen:-0}" -ge 3 ] 2>/dev/null; then
    nested=1
    say "nested virtualization: available ($chip, macOS $os_major) -- the demo VM uses it."
  else
    say "nested virtualization: not available here (${chip:-unknown chip}${os_major:+, macOS $os_major}): Lima's vz driver needs macOS 15+ and an Apple M3 or newer chip."
    say "nixlab try needs it for a VM fast enough to try. The downloadable demo image (no nested virtualization needed) is planned, not out yet."
    return 1
  fi
}

run_macos() {
  case "$1" in
    new) shift; new_repo "$@"; exit 0 ;;
    start) start_lab ;;
    try) try_nested_virt_check || exit 1 ;;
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
    say "runs the commands in a Lima VM ($("$limactl" --version)), its data in $LIMA_HOME"
    # In your repo: on to nixlab doctor, in the VM.
    repo_root >/dev/null || { say "(in your homelab repo's folder, this also runs nixlab doctor)"; exit 0; }
  fi
  case "$PWD/" in "$HOME"/*) ;; *) die "run this from inside your home folder (what the VM can see): $PWD isn't" ;; esac
  # This script, where the VM can read it.
  self="$CACHE/nixlab.sh"
  [ "$0" -ef "$self" ] 2>/dev/null || cp "$0" "$self"

  if ! "$limactl" list -q 2>/dev/null | grep -qx nixlab; then
    say "creating the VM (once: downloads a small Debian image)"
    nested_set=""
    [ "${nested:-0}" = 1 ] && nested_set=' | .nestedVirtualization = true'
    "$limactl" create --name nixlab --tty=false --vm-type vz --cpus 4 --memory 4 --disk 30 \
      --set ".mounts = [{\"location\": \"~\", \"writable\": true}] | .ssh.forwardAgent = true$nested_set" \
      template://debian-13 >/dev/null
  elif [ "$1" = try ] && [ "${nested:-0}" = 1 ]; then
    say "(if the nixlab Lima VM already existed without nested virtualization: limactl delete nixlab, then try again, to use it)"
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
