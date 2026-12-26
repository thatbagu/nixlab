# nixlab start: your first lab, step by step, without the docs. One machine
# for now (grow it into a cluster later with nixlab grow). It asks only what it can't
# find out, and drives the other tools: init (keys and secrets), discover
# and pair (the machine on your network, with the code on its screen),
# add-node (its entry and the install). It ends with your apps' addresses
# and what to set on your router.
#
# Every question can be answered ahead (tests, scripts): NIXLAB_USERNAME,
# NIXLAB_TIMEZONE, NIXLAB_SHAPE (simple|single), NIXLAB_DOMAIN,
# NIXLAB_CLOUDFLARE (yes|no), NIXLAB_CLOUDFLARE_TOKEN, NIXLAB_REPO (owner/name),
# NIXLAB_CREATE_REPO (y|n), NIXLAB_GITHUB=no (don't touch GitHub at all),
# NIXLAB_MACHINE (its address), NIXLAB_NODE_NAME, NIXLAB_DISK, NIXLAB_YES=1.
# nixlab.sh passes how the machine starts the installer: NIXLAB_BOOT_METHOD
# (usb|netboot|ssh|later), NIXLAB_USB_WRITTEN (set once it wrote the stick),
# NIXLAB_ISO_PATH (where it's cached, with netboot or later). With
# NIXLAB_BOOT_METHOD=ssh, this step only asks the machine's name: the
# machine already runs Linux, with SSH, and is installed with its own
# command afterwards, not through pairing. On macOS, nixlab.sh also passes
# what only the Mac can see: NIXLAB_LAN_SUBNET, NIXLAB_LAN_GATEWAY,
# NIXLAB_DISCOVERED_FILE.
{
  pkgs,
  mkTool,
  varsPath,
  tools,
  ...
}:

mkTool {
  name = "start";
  runtimeInputs = [
    pkgs.coreutils
    pkgs.gnused
    pkgs.gnugrep
    pkgs.iproute2
    pkgs.curl
    pkgs.jq
    pkgs.git
    pkgs.openssh
  ];
  text = ''
    vars=${varsPath}
    bold=$'\e[1m' dim=$'\e[2m' off=$'\e[0m'
    [[ -t 1 ]] || { bold="" dim="" off=""; }
    n=0
    step() { n=$((n + 1)); printf '\n%s%d. %s%s\n' "$bold" "$n" "$1" "$off"; }
    say() { printf '   %s\n' "$*"; }
    hint() { printf '   %s%s%s\n' "$dim" "$*" "$off"; }
    # ask VAR "question" default: the answer from $VAR, the terminal, or the default.
    ask() {
      local var=$1 question=$2 default=$3
      if [[ -n ''${!var:-} ]]; then reply=''${!var}
      elif [[ -t 0 ]]; then read -r -p "   $question [$default] " reply </dev/tty; reply=''${reply:-$default}
      else reply=$default; fi
    }
    confirmed() { [[ ''${NIXLAB_YES:-} == 1 ]]; }
    # commit "message": as you (your git identity), or as nixlab if git has none yet.
    commit() {
      if git config user.email >/dev/null; then git commit -qm "$1"
      else git -c user.name=nixlab -c user.email=nixlab@localhost commit -qm "$1"; fi
    }
    set_var() { # set_var key value: in vars.nix, on its `  key = ...;` line
      sed -i -E "s|^(  $1 *= *).*;(.*)$|\1$2;\2|" "$vars"
    }

    printf '%snixlab start%s: your first lab, step by step.\n' "$bold" "$off"
    hint "Enter accepts the answer in [brackets]. Ctrl-C stops; run it again to go on."

    # --- you ---------------------------------------------------------------
    step "You"
    if grep -q '^  username = "youruser";' "$vars"; then
      ask NIXLAB_USERNAME "Your user name on the machines:" "''${USER:-admin}"; set_var username "\"$reply\""
      tz=$(timedatectl show -p Timezone --value 2>/dev/null || cat /etc/timezone 2>/dev/null || echo UTC)
      ask NIXLAB_TIMEZONE "Time zone:" "$tz"; set_var timezone "\"$reply\""
    fi
    user=$(grep -oP '^  username = "\K[^"]+' "$vars")
    say "OK: $user, $(grep -oP '^  timezone = "\K[^"]+' "$vars")"

    # --- the lab's shape ---------------------------------------------------
    step "Your lab"
    say "This sets up one machine. Grow it into a cluster later with: nixlab grow"
    hint "Simple: lighter, apps run directly on the machine. Kubernetes: failover, single sign-on, more to run."
    ask NIXLAB_SHAPE "Simple (simple) or Kubernetes (single)?" simple
    case "$reply" in k*|single) shape=single ;; *) shape=simple ;; esac

    # --- your network ------------------------------------------------------
    step "Your network"
    gateway=''${NIXLAB_LAN_GATEWAY:-$(ip -4 route show default | awk '{print $3; exit}')}
    if [[ -n ''${NIXLAB_LAN_SUBNET:-} ]]; then subnet=$NIXLAB_LAN_SUBNET
    else
      dev=$(ip -4 route show default | awk '{print $5; exit}')
      subnet=$(ip -4 route show dev "$dev" scope link | awk '/\// {print $1; exit}')
    fi
    say "Found: network $subnet, router $gateway."
    ask NIXLAB_LAN_OK "Right? (y/n)" y
    if [[ $reply == n* ]]; then
      read -r -p "   Your network (e.g. 192.168.1.0/24): " subnet </dev/tty
      read -r -p "   Your router's address: " gateway </dev/tty
    fi
    sed -i -E "s|^(  lan\.subnet *= *).*;|\1\"$subnet\";|; s|^(  upstreamDns *= *).*;(.*)$|\1\"$gateway\";\2|" "$vars"

    # --- domain and certificates -------------------------------------------
    step "Your domain"
    hint "With a domain on Cloudflare, every app gets a real certificate. Without, nixlab runs its own: trust it once on each device."
    ask NIXLAB_CLOUDFLARE "Do you have a domain on Cloudflare? (y/n)" n
    if [[ $reply == y* ]]; then
      ask NIXLAB_DOMAIN "Your domain (apps will be <app>.<domain>):" "home.example.com"; domain=$reply
      while :; do
        token=''${NIXLAB_CLOUDFLARE_TOKEN:-}
        if [[ -z $token ]]; then
          hint "A token with Zone:DNS:Edit for that domain: https://dash.cloudflare.com/profile/api-tokens"
          read -r -s -p "   Cloudflare API token: " token </dev/tty; echo
        fi
        if curl -fsS -H "Authorization: Bearer $token" https://api.cloudflare.com/client/v4/user/tokens/verify | jq -e '.success' >/dev/null 2>&1; then
          say "OK: the token works."; break
        fi
        say "Cloudflare doesn't accept that token. Try again."; NIXLAB_CLOUDFLARE_TOKEN=""
        [[ -t 0 ]] || exit 1
      done
      set_var domain "\"$domain\""
      sed -i -E 's|^(  cloudflare\.enable *= *).*;|\1true;|' "$vars"
      cloudflare=true
    else
      ask NIXLAB_DOMAIN "A name for your lab's addresses:" "home.arpa"; domain=$reply
      set_var domain "\"$domain\""
      sed -i -E 's|^(  cloudflare\.enable *= *).*;|\1false;|' "$vars"
      cloudflare=false
      token=""
    fi

    # --- GitHub ------------------------------------------------------------
    step "Where your lab's repo lives"
    hint "Your machine upgrades itself from it. Secrets in it are encrypted, so it can be public."
    owner=$(command -v gh >/dev/null && gh api user -q .login 2>/dev/null || echo "you")
    ask NIXLAB_REPO "GitHub repo (owner/name):" "$owner/$(basename "$PWD")"; repo=$reply
    set_var gitRepository "\"https://github.com/$repo.git\""

    # --- keys and secrets --------------------------------------------------
    step "Keys and secrets"
    # (The settings changed above: init syncs the cluster's Secrets for them.)
    NIXLAB_SETTINGS_CHANGED=1 NIXLAB_SHAPE=$shape ${tools.init}/bin/nixlab-init
    if [[ -n $token ]]; then printf '%s' "$token" | ${tools.secrets}/bin/nixlab-secrets set cloudflare_token >/dev/null; say "OK: Cloudflare token stored, encrypted."; fi

    # --- the machine -------------------------------------------------------
    step "Your machine"
    method=''${NIXLAB_BOOT_METHOD:-usb}
    if [[ $method == ssh ]]; then
      say "It already runs Linux, with SSH: no installer needed."
      ask NIXLAB_NODE_NAME "A name for it:" home; name=$reply
    else
      if [[ -n ''${NIXLAB_USB_WRITTEN:-} ]]; then
        say "Boot it from the USB stick you just wrote."
      elif [[ $method == netboot ]]; then
        say "Run this, from another terminal, here: nixlab netboot"
        say "Then boot the machine from the network."
      elif [[ $method == later && -n ''${NIXLAB_ISO_PATH:-} ]]; then
        say "Write the installer (kept at $NIXLAB_ISO_PATH) to a USB stick, then boot from it"
        say "(the boot menu key: F12, F11, F8 or Esc on most PCs, F7 on Beelink, F10 on Intel NUCs)."
      else
        say "Start it from nixlab's installer:"
        say "  - a USB stick: download the installer from"
        say "    https://github.com/nixlab-sh/nixlab/releases/latest (nixlab-installer-x86_64-linux.iso, or aarch64 for ARM),"
        say "    write it to a stick (balenaEtcher, or: sudo dd if=<file> of=/dev/<stick> bs=4M), and boot from it"
        say "    (the boot menu key: F12, F11, F8 or Esc on most PCs, F7 on Beelink, F10 on Intel NUCs);"
        say "  - or the network: on a Linux machine here, nixlab netboot."
      fi
      say "It shows a pairing code on its screen and is found here within a minute."
      address=''${NIXLAB_MACHINE:-}
      while [[ -z $address ]]; do
        found=$(${tools.discover}/bin/nixlab-discover --json 2>/dev/null || echo '[]')
        count=$(jq length <<<"$found")
        if [[ $count -ge 1 ]]; then
          jq -r 'to_entries[] | "   \(.key + 1)) \(.value.host)  \(.value.address)  \(.value.arch)"' <<<"$found"
          read -r -p "   Which one? [1] (or type an address) " pick </dev/tty
          pick=''${pick:-1}
          if [[ $pick =~ ^[0-9]+$ && $pick -le $count ]]; then address=$(jq -r ".[$((pick - 1))].address" <<<"$found"); else address=$pick; fi
        else
          printf '\r   Waiting for a machine on your network... (or type its address and Enter) '
          if read -r -t 5 typed </dev/tty && [[ -n $typed ]]; then address=$typed; fi
        fi
      done
      printf '\n'
      hw=$(${tools.pair}/bin/nixlab-pair "$address" --json)
      say "$(jq -r '"\(.arch), \(.cpus) CPUs, \(.memory / 1073741824 | floor) GB RAM, TPM: \(if .tpm then "yes" else "no" end)"' <<<"$hw")"
      jq -r '.disks[] | select(.type == "disk") | "     /dev/\(.name)  \(.size / 1000000000 | floor) GB  \(.tran // "")  \(.model // "")"' <<<"$hw"
      ask NIXLAB_NODE_NAME "A name for this machine:" home; name=$reply
      ask NIXLAB_DISK "Install on (ERASED):" "$(jq -r '.proposedDisk // "/dev/sda"' <<<"$hw")"; disk=$reply

      if ! confirmed; then
        printf '\n   %sThis erases %s on %s and installs nixlab as "%s".%s\n' "$bold" "$disk" "$address" "$name" "$off"
        read -r -p "   Type the name to go ahead: " confirm </dev/tty
        [[ $confirm == "$name" ]] || { say "Stopped; nothing was changed on the machine."; exit 1; }
      fi
    fi

    # --- commit, push, install ---------------------------------------------
    step "Saving your lab"
    git add -A
    git diff --cached --quiet || commit "nixlab start"
    if [[ ''${NIXLAB_GITHUB:-yes} == no ]]; then
      hint "Not putting it on GitHub (NIXLAB_GITHUB=no)."
    elif command -v gh >/dev/null && gh auth status >/dev/null 2>&1; then
      if gh repo view "$repo" >/dev/null 2>&1; then
        git push -q || say "Couldn't push: push it yourself later (git push)."
      else
        # Without a terminal, only when asked to (NIXLAB_CREATE_REPO=y).
        if [[ -t 0 ]]; then d=y; else d=n; fi
        ask NIXLAB_CREATE_REPO "Create github.com/$repo (public) and push? (y/n)" "$d"
        if [[ $reply == y* ]]; then
          if err=$(gh repo create "$repo" --public --source . --push 2>&1); then say "OK: https://github.com/$repo"
          else say "Couldn't create it: $err"; hint "Fix that, then: gh repo create $repo --public --source . --push"; fi
        else
          hint "Later: gh repo create $repo --public --source . --push"
        fi
      fi
    else
      hint "To put it on GitHub: install gh (cli.github.com), then: gh auth login && gh repo create $repo --public --source . --push"
    fi

    if [[ $method == ssh ]]; then
      step "Install it"
      say "Once it's reachable: nixlab install $name root@<its address>"
      hint "(from this folder; it reads its hardware, partitions the disk, and installs nixlab)"
      exit 0
    fi

    step "Installing (10 to 30 minutes)"
    # (Committed and pushed below, as the rest is, unless NIXLAB_GITHUB=no.)
    NIXLAB_INSTALL=''${NIXLAB_INSTALL:-} ${tools.addNode}/bin/nixlab-add-node "$name" "root@$address" --master --disk "$disk" --address "$address" --yes --no-commit
    git add -A
    git diff --cached --quiet || commit "hosts: $name"
    if [[ ''${NIXLAB_GITHUB:-yes} != no ]] && git remote get-url origin >/dev/null 2>&1; then
      git push -q 2>/dev/null || hint "Couldn't push the machine's hardware config: git push, later."
    fi

    # --- done --------------------------------------------------------------
    step "Your lab is up"
    mac=$(jq -r .mac <<<"$hw")
    say "Log in: ssh -i ~/.ssh/nixlab-cluster $user@$address"
    say "Your apps: nixlab status --offline    The whole lab: nixlab status"
    printf '\n   %sOn your router%s (its admin page, usually http://%s):\n' "$bold" "$off" "$gateway"
    say "  - reserve $address for $mac (DHCP reservation), so the machine keeps its address;"
    say "  - set the DNS server it hands out to $address, so every device finds your apps by name."
    if [[ $cloudflare == false ]]; then
      say "  - on each device, trust your lab's own certificate authority once, so browsers don't warn:"
      if [[ $shape == simple ]]; then
        say "    scp $user@$address:/var/lib/caddy/.local/share/caddy/pki/authorities/local/root.crt nixlab-ca.crt"
      else
        say "    how to get it: https://nixlab.sh/docs/services.html#cert-manager"
      fi
      say "    then open the certificate file and mark it trusted (macOS: Keychain Access; phones: install it as a profile)."
    fi
    say ""
    say "Add apps: apps.<name>.enable = true in vars.nix (the App Catalog), then commit and push."
  '';
}
