# nixlab grow <name> <root@IP> [--master] [--disk /dev/...] [--address IP]
#   [--yes] [--dry-run] [--no-commit]: one machine (profile = "single")
# becomes a cluster, without reinstalling it: vars.nix gets profile =
# "cluster" and Kubernetes on, committed and pushed, then the new machine is
# added (nixlab add-node). At its next upgrade the machine you have becomes
# the cluster's first master in place (k3s with etcd, MetalLB and Longhorn
# by the cluster's defaults), the new one joins it, and each app that now
# runs on Kubernetes takes its data along through the runtime switch's
# handover (modules/apps/handover: its per-app backups on S3).
#
# What a push alone can't do: know which apps run natively now, with data
# that has to come along. Built from the lab (appsData, catalogApps), it
# refuses before changing anything when an app would move without a way to
# carry its data (no per-app backups to S3), or can't carry it at all
# (move.enable = false), and when a service has no address of its own yet
# (on a cluster they leave the node's address for MetalLB's).
{
  pkgs,
  lib,
  nixlab,
  vars,
  mkTool,
  saveHelpers,
  varsPath,
  appsData ? null,
  catalogApps ? null,
  ...
}:

let
  d = vars._nixlab.derived;
  single = vars.profile == "single";
  transport = vars.backups.apps.enable && d.backups.appsRepository != null;
  first = nixlab.nodes.firstMaster vars;
  box = if first == null then "your machine" else first.hostname;
  entries = if catalogApps == null then { } else catalogApps.catalog;
  handover = if catalogApps == null then { } else catalogApps.handover;
  native = if appsData == null then { } else appsData.native;
  # The apps running natively now that go to Kubernetes once it's on (the
  # catalog's, with no runtime of their own set and a Kubernetes side),
  # with data on the node.
  movers = lib.filter (
    n:
    (vars.apps.${n}.runtime or null) == null
    && handover ? ${n}
    && lib.elem "kubernetes" (nixlab.catalog.runtimesOf entries.${n})
    && lib.any (v: (v.native or null) != null) (lib.attrValues handover.${n}.volumes)
  ) (lib.attrNames native);
  stuck = lib.filter (n: !handover.${n}.move.enable) movers;
  # The services that leave the node's address for one of their own.
  addresses = lib.filter (s: s.on && s.address == null) [
    {
      setting = "gateway.address";
      on = vars.ingress.enable;
      inherit (vars.gateway) address;
    }
    {
      setting = "dns.address";
      on = vars.dns.enable;
      inherit (vars.dns) address;
    }
    {
      setting = "vpn.address";
      on = vars.vpn.enable;
      inherit (vars.vpn) address;
    }
  ];
  missing =
    lib.optional (addresses != [ ] && vars.metallbPool == "") "metallbPool"
    ++ map (s: s.setting) addresses;
  list = lib.concatStringsSep ", ";
  # What it refuses, the first that holds ("" for none).
  refusal = lib.findFirst (r: r != "") "" [
    (lib.optionalString (
      !single
    ) "This lab is a cluster already (profile = \"cluster\"): add machines with nixlab add-node.")
    (lib.optionalString (movers != [ ] && !transport) (
      "These apps run natively with data, and go to Kubernetes on a cluster: ${list movers}. Their data goes along through their per-app backups on S3, which are off: turn them on first (backups.apps.enable, backups.target = \"s3://...\": docs/backups.md#per-app-backups), push, and run this again. Or keep an app where it is: apps.<name>.runtime = \"native\"."
    ))
    (lib.optionalString (stuck != [ ]) (
      "These apps can't take their data to Kubernetes: ${
        lib.concatMapStringsSep "; " (n: "${n} (${handover.${n}.move.reason})") stuck
      }. Keep them native (apps.<name>.runtime = \"native\"), or start them fresh there (apps.<name>.fresh = true), then run this again."
    ))
    (lib.optionalString (missing != [ ]) (
      "On a cluster, services get addresses of their own (MetalLB) instead of the node's: set ${list missing} in ${varsPath} (metallbPool: a range in your LAN outside your DHCP range; each address from it), then run this again."
    ))
  ];
in
mkTool {
  name = "grow";
  runtimeInputs = with pkgs; [
    coreutils
    gnugrep
    gnused
    git
    nix
  ];
  text = ''
    usage() { echo "usage: nixlab grow <name> <root@IP> [--master] [--disk /dev/sda] [--address IP] [--yes] [--dry-run] [--no-commit]" >&2; exit 2; }
    die() { echo "$*" >&2; exit 1; }
    name=''${1:-}; target=''${2:-}
    [[ -n "$name" && -n "$target" ]] || usage
    shift 2
    pass=() dry=0 no_commit=0
    while [[ $# -gt 0 ]]; do
      case "$1" in
        --master | --yes) pass+=("$1") ;;
        --disk | --address) pass+=("$1" "''${2:?$1 needs a value}"); shift ;;
        --dry-run) dry=1 ;;
        --no-commit) no_commit=1; pass+=("$1") ;;
        *) usage ;;
      esac
      shift
    done
    # What it refuses, before changing anything (the first that holds).
    refusal=${lib.escapeShellArg refusal}
    [[ -z $refusal ]] || die "$refusal"
    [[ "$name" =~ ^[a-z][a-z0-9-]*$ ]] || die "Name: lowercase letters, digits and -."
    ${lib.concatMapStrings (n: ''
      [[ "$name" == ${lib.escapeShellArg n} ]] && die "$name is already in ${varsPath}."
    '') (lib.attrNames vars.nodes ++ map (n: n.hostname) (lib.attrValues vars.nodes))}

    file=${varsPath}
    echo "Growing into a cluster, without reinstalling ${box}:"
    echo "  1. ${varsPath}: profile = \"cluster\", Kubernetes on; committed and pushed"
    echo "  2. nixlab add-node $name $target ''${pass[*]}"
    echo "  3. at its next upgrade (tonight, or now: nixlab upgrade ${box}), ${box} becomes the cluster's first master, keeping its data; $name joins it"
    ${lib.optionalString (movers != [ ]) ''
      echo "  4. ${list movers}: each one moves onto Kubernetes, its data handed over through its per-app backups (nixlab status shows the handovers)"
    ''}
    ${lib.optionalString (vars.ingress.enable || vars.dns.enable || vars.vpn.enable) ''
      echo "Then point your router at the services' new addresses:${lib.optionalString vars.ingress.enable " the gateway at ${toString vars.gateway.address},"}${lib.optionalString vars.dns.enable " DNS at ${toString vars.dns.address},"}${lib.optionalString vars.vpn.enable " the VPN's port forward to ${toString vars.vpn.address},"} no longer ${box}'s own."
    ''}
    [[ $dry == 0 ]] || exit 0

    grep -qE '^  profile = "single";' "$file" || die "Can't find '  profile = \"single\";' in $file: set profile = \"cluster\" (and kubernetes.enable = true) by hand, push, then nixlab add-node $name $target."
    ${saveHelpers}
    save_check "$file"
    sed -i -e 's|^  profile = "single";|  profile = "cluster";|' -e 's|^  kubernetes.enable = false;.*|  kubernetes.enable = true;|' "$file"
    echo "${varsPath}: profile = \"cluster\", kubernetes.enable = true."
    save "lab: grow into a cluster (profile = \"cluster\")" "$file"
    # (NIXLAB_ADD_NODE: the tests' stand-in.) A fresh evaluation, which
    # knows the new profile.
    if [[ -n "''${NIXLAB_ADD_NODE:-}" ]]; then "$NIXLAB_ADD_NODE" "$name" "$target" "''${pass[@]}"
    else nix run .#add-node -- "$name" "$target" "''${pass[@]}"; fi
  '';
}
