# nixlab replace-node <old> <new> <target> [--disk /dev/...] [--no-wait]
#   [--yes] [--dry-run] [--no-commit]: put a new machine in place of a node,
# e.g. a dead one. The old node is drained (from another master), its entry
# in vars.nix becomes the new one's (same role, tags, disk), the new machine
# is installed (nixlab install), the change committed and pushed
# (--no-commit: not), and once it's Ready the old node object and its
# Longhorn disk are forgotten. <target>: root@<its IP>.
{
  pkgs,
  lib,
  nixlab,
  vars,
  mkTool,
  sshHelpers,
  varsPath,
  hostsDir,
  saveHelpers,
  ...
}:

let
  k8s = vars._nixlab.derived;
  # Settings with their defaults (modules/vars/options.nix): not written into
  # the new entry when they have them.
  defaults = {
    clusterInit = false;
    system = "x86_64-linux";
    encrypt = false;
  };
  plain = v: builtins.isString v || builtins.isInt v || builtins.isFloat v || builtins.isBool v;
  # What the script needs to know about each node (by its key in nodes).
  info =
    key: n:
    let
      # Its other settings (encrypt, system, ...) carry over; Wake-on-LAN
      # doesn't (the new machine has its own MAC). Only plain values:
      # anything else, by hand.
      others = lib.filterAttrs (k: v: (defaults.${k} or null) != v) (
        removeAttrs n [
          "hostname"
          "master"
          "disk"
          "tags"
          "address"
          "wakeOnLan"
        ]
      );
      otherMaster = lib.findFirst (k: k != key && vars.nodes.${k}.master) null (lib.attrNames vars.nodes);
    in
    {
      inherit (n)
        hostname
        master
        disk
        tags
        ;
      # The others, as Nix: " name = value;" each.
      extra = lib.concatStrings (
        lib.mapAttrsToList (
          k: v: " ${k} = ${if builtins.isString v then lib.strings.escapeNixString v else builtins.toJSON v};"
        ) (lib.filterAttrs (_: plain) others)
      );
      manual = lib.attrNames (lib.filterAttrs (_: v: !plain v) others);
      wakeOnLan = n ? wakeOnLan;
      # The cluster side runs on another master (the old node may be gone).
      masterAddress =
        if otherMaster == null then "" else nixlab.nodes.sshAddress vars.nodes.${otherMaster};
    };
in
mkTool {
  name = "replace-node";
  runtimeInputs = with pkgs; [
    coreutils
    gnugrep
    gnused
    gawk
    git
    jq
    nix
    openssh
  ];
  text = ''
    usage() { echo "usage: nixlab replace-node <old> <new> <root@IP> [--disk /dev/sda] [--no-wait] [--yes] [--dry-run] [--no-commit]" >&2; exit 2; }
    old=''${1:-}; new=''${2:-}; target=''${3:-}
    [[ -n "$old" && -n "$new" && -n "$target" ]] || usage
    shift 3
    disk="" wait=1 yes=0 dry=0 no_commit=0
    while [[ $# -gt 0 ]]; do
      case "$1" in
        --disk) disk=''${2:?--disk needs a device}; shift ;;
        --no-wait) wait=0 ;;
        --yes) yes=1 ;;
        --dry-run) dry=1 ;;
        --no-commit) no_commit=1 ;;
        *) usage ;;
      esac
      shift
    done
    [[ "$new" =~ ^[a-z][a-z0-9-]*$ ]] || { echo "Name: lowercase letters, digits and -." >&2; exit 1; }

    ${sshHelpers}

    # The nodes, from vars.nix (nix run builds this tool from your checkout).
    file=${varsPath}
    nodes=${lib.escapeShellArg (builtins.toJSON (lib.mapAttrs info vars.nodes))}

    entry=$(jq -c --arg n "$old" 'to_entries | map(select(.key == $n or .value.hostname == $n)) | first // empty' <<<"$nodes")
    [[ -n "$entry" ]] || { echo "$old isn't a node in $file." >&2; exit 1; }
    oldKey=$(jq -r .key <<<"$entry")
    oldHost=$(jq -r .value.hostname <<<"$entry")
    isMaster=$(jq -r .value.master <<<"$entry")
    [[ -n "$disk" ]] || disk=$(jq -r .value.disk <<<"$entry")
    # The old node's tags, its own name (if tagged with it) renamed to the new one.
    tags=$(jq -r '.value.tags | map(if . == $old then $new else . end | tojson) | join(" ")' --arg old "$oldHost" --arg new "$new" <<<"$entry")
    manual=$(jq -r '.value.manual | join(", ")' <<<"$entry")
    if [[ -n "$manual" ]]; then
      echo "$oldKey has settings this tool can't copy ($manual): replace it with $new in $file by hand, then: nixlab install $new $target" >&2
      exit 1
    fi
    extraNix=$(jq -r .value.extra <<<"$entry")
    noWol=$(jq -r 'if .value.wakeOnLan then "yes" else "" end' <<<"$entry")
    if jq -e --arg n "$new" 'to_entries | any(.key == $n or .value.hostname == $n)' <<<"$nodes" >/dev/null; then
      echo "$new is already in $file." >&2; exit 1
    fi
    address=''${target#*@}
    # Everything that could stop the edit, checked before anything changes.
    lines=$(grep -nE "^[[:space:]]*''${oldKey}[[:space:]]*=[[:space:]]*\{.*\};[[:space:]]*$" "$file" | cut -d: -f1)
    [[ $(wc -w <<<"$lines") == 1 ]] || { echo "$oldKey's entry in $file spans several lines: replace it with $new by hand, then: nixlab install $new $target" >&2; exit 1; }
    grep -qE '^[[:space:]]*nodes[[:space:]]*=[[:space:]]*\{' "$file" || { echo "Can't find 'nodes = {' in $file: add $new by hand (docs/adding-nodes.md)." >&2; exit 1; }

    master=$(jq -r .value.masterAddress <<<"$entry")
    [[ -n "$master" ]] || { echo "$old is the only master: replacing it starts a new cluster. Use nixlab reinstall --new-cluster (and restore your apps)." >&2; exit 1; }

    echo "Replacing $old with $new ($target): $([[ $isMaster == true ]] && echo master || echo worker), $disk."
    if [[ $dry == 1 ]]; then
      echo "Would:"
      echo "  - drain $oldHost (on $master)"
      echo "  - in $file: replace $oldKey's entry with $new ($address)"
      echo "  - install $new: nixlab install $new $target --yes"
      [[ $no_commit == 1 ]] || echo "  - commit and push $file and ${hostsDir}/$new/"
      [[ $wait == 1 ]] && echo "  - wait for $new to be Ready"
      echo "  - delete the node $oldHost from the cluster${
        if k8s.layers.longhorn then ", and forget its Longhorn disk" else ""
      }"
      exit 0
    fi
    if [[ $yes == 0 ]]; then
      [[ -t 0 ]] || { echo "Add --yes to go ahead (or --dry-run to see the steps)." >&2; exit 1; }
      read -r -p "This erases $target's disk. Go ahead? [y/N] " ok
      [[ "$ok" == [yY]* ]] || exit 1
    fi

    echo "==> Draining $oldHost"
    kube "$master" "drain $oldHost --ignore-daemonsets --delete-emptydir-data --timeout=300s" \
      || echo "    couldn't drain $oldHost (gone already?): going on" >&2

    echo "==> $file: $oldKey becomes $new"
    ${saveHelpers}
    save_check "$file" "${hostsDir}/$new"
    sed -i "''${lines}d" "$file"
    newEntry=$(printf '    %s = { hostname = "%s"; master = %s; disk = "%s"; tags = [ %s ]; address = "%s";%s };' "$new" "$new" "$isMaster" "$disk" "$tags" "$address" "$extraNix")
    # After the first "nodes = {", whatever its indentation (awk: the entry
    # has slashes).
    E="$newEntry" awk '!done && /^[[:space:]]*nodes[[:space:]]*=[[:space:]]*[{]/ { print; print ENVIRON["E"]; done = 1; next } 1' "$file" > "$file.tmp" && mv "$file.tmp" "$file"
    git add "$file"
    [[ -z "$noWol" ]] || echo "    $oldKey's wakeOnLan isn't copied (the new machine has its own MAC): add nodes.$new.wakeOnLan if you use it"

    echo "==> Installing $new"
    # A fresh evaluation, which knows the new node. (NIXLAB_INSTALL: the
    # tests' stand-in.)
    if [[ -n "''${NIXLAB_INSTALL:-}" ]]; then "$NIXLAB_INSTALL" "$new" "$target" --yes --no-commit
    else nix run .#install -- "$new" "$target" --yes --no-commit; fi
    saved=0
    save "nodes: replace $old with $new" "$file" "${hostsDir}/$new" || saved=$?

    if [[ $wait == 1 ]]; then
      echo "==> Waiting for $new to be Ready"
      for _ in $(seq 90); do
        [[ $(kube "$master" "get node $new -o jsonpath='{.status.conditions[?(@.type==\"Ready\")].status}'" 2>/dev/null) == True ]] && break
        sleep 10
      done
    fi

    echo "==> Forgetting $oldHost"
    kube "$master" "delete node $oldHost --ignore-not-found" >/dev/null || echo "    couldn't delete the node $oldHost: kubectl delete node $oldHost" >&2
    ${lib.optionalString k8s.layers.longhorn ''
      on "$master" "sudo nixlab-longhorn-reset-node $oldHost --yes" >/dev/null 2>&1 \
        || echo "    Longhorn: on a master, nixlab-longhorn-reset-node $oldHost" >&2
    ''}
    echo "Done: $new replaced $old."
    exit "$saved"
  '';
}
