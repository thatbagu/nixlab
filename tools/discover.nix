# nixlab discover: find machines running nixlab's installer on your network
# (mDNS: they announce _nixlab-installer._tcp, see installer-pairing.nix).
# On macOS the Lima VM can't see your network's multicast, so nixlab.sh
# discovers on the Mac itself (dns-sd) and passes the result in.
{ pkgs, mkTool, ... }:

mkTool {
  name = "discover";
  runtimeInputs = [
    pkgs.avahi
    pkgs.dig
    pkgs.coreutils
    pkgs.gawk
    pkgs.jq
  ];
  text = ''
    json=false
    case "''${1:-}" in
      --json) json=true ;;
      "") ;;
      *) echo "usage: nixlab discover [--json]" >&2; exit 2 ;;
    esac

    # From nixlab.sh on macOS: what dns-sd keeps finding on the Mac (a file
    # it refreshes), or a fixed list (tests).
    if [[ -n ''${NIXLAB_DISCOVERED_FILE:-} ]]; then
      found=$(cat "$NIXLAB_DISCOVERED_FILE" 2>/dev/null || true)
    elif [[ -n ''${NIXLAB_DISCOVERED:-} ]]; then
      found=$NIXLAB_DISCOVERED
    else
      if out=$(timeout 8 avahi-browse --resolve --parsable --terminate _nixlab-installer._tcp 2>&1) \
        || ! grep -qi 'daemon not running\|Failed to create client' <<<"$out"; then
        # =;eth0;IPv4;<name>;_nixlab-installer._tcp;local;<host>;<address>;22;"v=1" "arch=..."
        found=$(awk -F';' '$1 == "=" && $3 == "IPv4" {
            arch = "?"; if (match($10, /arch=[^" ]+/)) arch = substr($10, RSTART + 5, RLENGTH - 5)
            print $7 "\t" $8 "\t" arch
          }' <<<"$out" | sort -u)
      else
        # No avahi-daemon here (common on NixOS): ask the network directly. A
        # one-shot mDNS query from another port than 5353 is answered straight
        # back (RFC 6762, 6.7), so no daemon is needed; dig keeps the first
        # answer, so this finds one installer at a time.
        mdns() { dig +short +time=2 +tries=1 -p 5353 @224.0.0.251 "$@" 2>/dev/null || true; }
        found=""
        while IFS= read -r inst; do
          [[ -n $inst ]] || continue
          srv=$(mdns "$inst" SRV | head -n 1) # 0 0 22 <host>.local.
          host=''${srv##* }
          host=''${host%.}
          [[ -n $host ]] || continue
          addr=$(mdns "$host" A | head -n 1)
          arch=$(mdns "$inst" TXT | grep -o 'arch=[^" ]*' | head -n 1 | cut -d= -f2 || true)
          [[ -n $addr ]] && found+="$host"$'\t'"$addr"$'\t'"''${arch:-?}"$'\n'
        done < <(mdns _nixlab-installer._tcp.local PTR)
        found=''${found%$'\n'}
      fi
    fi

    if $json; then
      jq -R -s -c 'split("\n") | map(select(length > 0) | split("\t") | {host: .[0], address: .[1], arch: .[2]})' <<<"$found"
      exit 0
    fi
    if [[ -z $found ]]; then
      echo "No installer found on your network yet."
      echo "Boot a machine from nixlab's installer (the USB stick, or nixlab netboot); it announces itself within a minute."
      exit 1
    fi
    printf '%-28s %-16s %s\n' MACHINE ADDRESS ARCH
    while IFS=$'\t' read -r host address arch; do
      printf '%-28s %-16s %s\n' "$host" "$address" "$arch"
    done <<<"$found"
  '';
}
