# nixlab wake <node>... | --all: wake nodes with Wake-on-LAN
# (vars.nix nodes.<name>.wakeOnLan), from any machine on the same LAN. The
# same packet the other tools send when a node doesn't answer (wakeHelpers
# in tools/default.nix).
{
  lib,
  vars,
  mkTool,
  wakeHelpers,
  ...
}:

let
  wakeable = lib.filterAttrs (_: n: n ? wakeOnLan) vars.nodes;
in
mkTool {
  name = "wake";
  text = ''
    ${wakeHelpers}
    names=(${lib.concatMapStringsSep " " lib.escapeShellArg (lib.attrNames wakeable)})
    if [[ $# == 0 ]]; then
      echo "usage: nixlab wake <node>... | --all" >&2
      echo "nodes with Wake-on-LAN: ''${names[*]}" >&2
      exit 2
    fi
    if [[ $1 == --all ]]; then set -- "''${names[@]}"; fi
    for node in "$@"; do
      mac=''${wol_mac[$node]:-}
      if [[ -z $mac ]]; then echo "$node: no wakeOnLan in vars.nix" >&2; exit 1; fi
      wake_send "$mac"
      echo "sent a wake-up to $node ($mac)"
    done
  '';
}
