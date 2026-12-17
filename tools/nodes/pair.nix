# nixlab pair <address>: give a machine running nixlab's installer your
# cluster key, with the code it shows on its screen, then read its hardware
# and propose the disk to install on.
#
# One SSH connection, password only, the key sent through it: any other
# failed login first (ssh-copy-id's trial of the new key, keys from your
# agent) counts against you, and the installer makes a source that fails
# wait 30 seconds and more (installer-pairing.nix).
#
# The installer is ephemeral, with a new host key each boot: its key is
# neither checked nor remembered (a remembered one from an earlier boot would
# turn off password login, failing as if the code were wrong).
{ pkgs, mkTool, ... }:

mkTool {
  name = "pair";
  runtimeInputs = [
    pkgs.openssh
    pkgs.coreutils
    pkgs.jq
  ];
  text = ''
    usage() { echo "usage: nixlab pair <address> [--key ~/.ssh/nixlab-cluster] [--json]" >&2; exit 2; }
    address="" key="$HOME/.ssh/nixlab-cluster" json=false
    while [[ $# -gt 0 ]]; do
      case "$1" in
        --key) key="''${2:?}"; shift 2 ;;
        --json) json=true; shift ;;
        -*) usage ;;
        *) [[ -z $address ]] || usage; address="$1"; shift ;;
      esac
    done
    [[ -n $address ]] || usage
    [[ -f $key && -f $key.pub ]] || { echo "No cluster key at $key: run nixlab doctor --fix first." >&2; exit 1; }

    ssh_opts=(-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o GlobalKnownHostsFile=/dev/null
      -o ConnectTimeout=10 -o LogLevel=ERROR)
    say() { $json || echo "$@"; }

    # Already paired (the key works): nothing to ask.
    if ! ssh "''${ssh_opts[@]}" -o BatchMode=yes -o IdentitiesOnly=yes -i "$key" "root@$address" true 2>/dev/null; then
      askpass=$(mktemp)
      trap 'rm -f "$askpass"' EXIT
      # shellcheck disable=SC2016 # the askpass script reads the code when ssh runs it
      printf '#!/bin/sh\nprintf "%%s\\n" "$NIXLAB_PAIRING_CODE"\n' > "$askpass"
      chmod 700 "$askpass"
      for attempt in 1 2 3 4 5; do
        if [[ -n ''${NIXLAB_PAIRING_CODE:-} && $attempt == 1 ]]; then
          code=$NIXLAB_PAIRING_CODE
        else
          read -r -p "Pairing code on $address's screen: " code </dev/tty
        fi
        code=''${code//[^0-9]/}
        if [[ ''${#code} != 6 ]]; then echo "The code is 6 digits." >&2; continue; fi
        if err=$(NIXLAB_PAIRING_CODE=$code SSH_ASKPASS="$askpass" SSH_ASKPASS_REQUIRE=force \
          ssh "''${ssh_opts[@]}" -o PubkeyAuthentication=no -o PreferredAuthentications=password \
            -o NumberOfPasswordPrompts=1 "root@$address" \
            'umask 077; mkdir -p ~/.ssh; cat >> ~/.ssh/authorized_keys' < "$key.pub" 2>&1 >/dev/null); then
          break
        fi
        # Nothing to pair with there: said as it is, not as a wrong code.
        case $err in
          *"Connection refused"* | *"timed out"* | *"No route to host"* | *"Network is unreachable"* | *"Could not resolve"* | *"not known"*)
            echo "Couldn't reach $address:" >&2
            printf '    %s\n' "$err" >&2
            echo "Is the machine on, running nixlab's installer, at that address?" >&2
            exit 1 ;;
        esac
        [[ $attempt == 5 ]] && { echo "Pairing failed. Reboot the machine for a new code, then try again." >&2; exit 1; }
        wait=$(( 30 * attempt + 5 ))
        # A refused login is a wrong code; a dropped connection, the machine
        # still making this one wait; anything else, shown.
        if [[ $err == *"Permission denied"* ]]; then
          echo "That didn't work: a wrong code." >&2
        else
          echo "That didn't work:" >&2
          printf '    %s\n' "''${err:-ssh failed}" >&2
        fi
        echo "The machine makes you wait after a failed try:" >&2
        for ((s = wait; s > 0; s--)); do printf '\r  try again in %3ds ' "$s" >&2; sleep 1; done
        printf '\r%30s\r' "" >&2
      done
      ssh "''${ssh_opts[@]}" -o BatchMode=yes -o IdentitiesOnly=yes -i "$key" "root@$address" true \
        || { echo "Paired, but the key doesn't log in. Is $address the machine that showed the code?" >&2; exit 1; }
      say "Paired with $address."
    fi

    # The hardware, and the disk to install on: the largest internal disk,
    # never the stick the installer runs from (it holds /iso). The machine
    # sends plain values; the JSON is put together here.
    # shellcheck disable=SC2016 # expanded on the machine, not here
    raw=$(ssh "''${ssh_opts[@]}" -o BatchMode=yes -o IdentitiesOnly=yes -i "$key" "root@$address" '
      uname -m; nproc; awk "/MemTotal/ {print \$2 * 1024}" /proc/meminfo
      if [ -e /sys/class/tpm/tpm0 ]; then echo true; else echo false; fi
      for i in /sys/class/net/*; do n=''${i##*/}; [ "$n" = lo ] || { cat "$i/address"; break; }; done
      src=$(findmnt -n -o SOURCE /iso 2>/dev/null || true); b=""
      if [ -n "$src" ]; then b=$(lsblk -n -o PKNAME "$src" | head -1); [ -n "$b" ] || b=''${src##*/}; fi
      echo "$b"
      lsblk -J -b -d -o NAME,SIZE,TYPE,RM,TRAN,MODEL,SERIAL
    ')
    { read -r arch; read -r cpus; read -r memory; read -r tpm; read -r mac; read -r boot; disks=$(cat); } <<<"$raw"
    hw=$(jq -n --arg arch "$arch" --argjson cpus "$cpus" --argjson memory "$memory" --argjson tpm "$tpm" \
      --arg mac "$mac" --arg boot "$boot" --argjson lsblk "$disks" \
      '{arch: $arch, cpus: $cpus, memory: $memory, tpm: $tpm, mac: $mac, boot: $boot, disks: $lsblk.blockdevices}')
    proposed=$(jq -r '
      [.disks[] | select(.type == "disk" and (.rm | tostring) != "true" and (.rm | tostring) != "1"
        and .tran != "usb" and .name != $boot)] | sort_by(.size) | reverse | .[0].name // ""
    ' --arg boot "$(jq -r .boot <<<"$hw")" <<<"$hw")

    if $json; then
      jq -c --arg address "$address" --arg disk "$proposed" '. + {address: $address, proposedDisk: (if $disk == "" then null else "/dev/" + $disk end)}' <<<"$hw"
      exit 0
    fi
    jq -r '"  \(.arch), \(.cpus) CPUs, \(.memory / 1073741824 | floor) GB RAM, TPM: \(if .tpm then "yes" else "no" end), network card \(.mac)"' <<<"$hw"
    echo "  Disks:"
    jq -r '.disks[] | select(.type == "disk") | "    /dev/\(.name)  \(.size / 1000000000 | floor) GB  \(.tran // "")  \(.model // "")"' <<<"$hw"
    if [[ -n $proposed ]]; then
      echo "  Proposed for nixlab (erased at install): /dev/$proposed"
    else
      echo "  No internal disk found to install on."
    fi
  '';
}
