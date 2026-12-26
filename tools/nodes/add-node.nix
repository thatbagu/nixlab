# nixlab add-node <name> <target> [--master] [--disk /dev/...] [--address IP]
#   [--yes] [--dry-run] [--no-commit]: add a machine to the lab in one go:
# its entry in vars.nix, then the install (nixlab install: hardware config,
# disk, the node's configuration, its age key), then both committed and
# pushed (--no-commit: not). It joins the cluster when it boots. <target>:
# root@<its IP> (or a user with sudo) on any Linux with SSH.
{
  pkgs,
  lib,
  vars,
  mkTool,
  saveHelpers,
  varsPath,
  hostsDir,
  ...
}:

mkTool {
  name = "add-node";
  runtimeInputs = with pkgs; [
    coreutils
    gnugrep
    gnused
    git
    nix
  ];
  text = ''
    usage() { echo "usage: nixlab add-node <name> <root@IP> [--master] [--disk /dev/sda] [--address IP] [--yes] [--dry-run] [--no-commit]" >&2; exit 2; }
    name=''${1:-}; target=''${2:-}
    [[ -n "$name" && -n "$target" ]] || usage
    shift 2
    master=false disk=/dev/sda address="" yes="" dry=0 no_commit=0
    while [[ $# -gt 0 ]]; do
      case "$1" in
        --master) master=true ;;
        --disk) disk=''${2:?--disk needs a device}; shift ;;
        --address) address=''${2:?--address needs an IP}; shift ;;
        --yes) yes=--yes ;;
        --dry-run) dry=1 ;;
        --no-commit) no_commit=1 ;;
        *) usage ;;
      esac
      shift
    done
    # One machine already (nixlab start adds the first one with this too).
    grow=${if vars.profile == "single" && vars.nodes != { } then "1" else "0"}
    if [[ $grow == 1 ]]; then
      echo "This lab is one machine (profile = \"single\"): nixlab grow $name $target makes it a cluster, keeping this one as its first master." >&2
      exit 1
    fi
    [[ "$name" =~ ^[a-z][a-z0-9-]*$ ]] || { echo "Name: lowercase letters, digits and -." >&2; exit 1; }
    ${lib.concatMapStrings (n: ''
      [[ "$name" == ${lib.escapeShellArg n} ]] && { echo "$name is already in ${varsPath}." >&2; exit 1; }
    '') (lib.attrNames vars.nodes ++ map (n: n.hostname) (lib.attrValues vars.nodes))}
    # Its fixed address: the one you reach it at now, unless you say otherwise.
    [[ -n "$address" ]] || address=''${target#*@}
    role=worker; [[ $master == true ]] && role=master

    file=${varsPath}
    entry=$(printf '    %s = { hostname = "%s"; master = %s; disk = "%s"; tags = [ "homelab" "%s" ]; address = "%s"; };' "$name" "$name" "$master" "$disk" "$role" "$address")
    if [[ $dry == 1 ]]; then
      echo "Would add to $file:"; echo "$entry"
      echo "then run: nixlab install $name $target $yes"
      exit 0
    fi
    grep -qE '^  nodes = \{' "$file" || { echo "Can't find '  nodes = {' in $file: add the node by hand (docs/adding-nodes.md)." >&2; exit 1; }
    ${saveHelpers}
    save_check "$file" "${hostsDir}/$name"
    sed -i "/^  nodes = {/a\\
    $entry" "$file"
    # (Nix only sees files git knows.)
    git add "$file"
    echo "Added $name to $file ($role, $disk, $address)."
    # A fresh evaluation, which knows the new node; it leaves the commit to
    # this. (NIXLAB_INSTALL: the tests' stand-in.)
    rc=0
    if [[ -n "''${NIXLAB_INSTALL:-}" ]]; then "$NIXLAB_INSTALL" "$name" "$target" $yes --no-commit || rc=$?
    else nix run .#install -- "$name" "$target" $yes --no-commit || rc=$?; fi
    # Its entry and hardware config, together (without the hardware config
    # the repo doesn't build: then nothing, and the install commits both
    # once it works).
    if [[ -f ${hostsDir}/$name/hardware-configuration.nix ]]; then
      save "nodes: add $name" "$file" "${hostsDir}/$name" || rc=$?
    elif [[ $rc != 0 ]]; then
      echo "Not committed: $file has $name's entry. Once the install works (nixlab install $name $target), it commits it with the hardware config." >&2
    fi
    exit "$rc"
  '';
}
