# How the tools reach the lab from your machine (nixlab status, nixlab
# exec): over SSH, as vars.username, at each node's address (else
# <hostname>.local); NIXLAB_SSH replaces ssh (the tests' fake one). The
# cluster's view is a master's kubectl, with k3s's kubeconfig.
{
  lib,
  nixlab,
  vars,
}:

let
  addressOf = nixlab.nodes.sshAddress;
  nodes = lib.attrValues vars.nodes;
  masters = lib.filter (n: n.master or false) nodes;
  # name|hostname) echo <address> ;;  for each node.
  addressCases = lib.concatStrings (
    lib.mapAttrsToList (
      name: n:
      "${
        lib.concatMapStringsSep "|" lib.escapeShellArg (
          lib.unique [
            name
            n.hostname
          ]
        )
      }) echo ${lib.escapeShellArg (addressOf n)} ;;\n"
    ) vars.nodes
  );
in
{
  inherit addressOf nodes;
  kubeconfig = "/etc/rancher/k3s/k3s.yaml";
  # Bash: $SSH and $ssh_opts; on <address> <command>; masters (their
  # addresses); first_master (the first that answers); node_address
  # <hostname> (a node's address, by its hostname or its name in vars.nix).
  shell = ''
    SSH=''${NIXLAB_SSH:-ssh}
    ssh_opts=(-o BatchMode=yes -o ConnectTimeout=5)
    user=${lib.escapeShellArg vars.username}
    on() { $SSH "''${ssh_opts[@]}" "$user@$1" "$2"; }
    masters=(${lib.concatMapStringsSep " " (n: lib.escapeShellArg (addressOf n)) masters})
    # (Not every tool uses every helper.)
    # shellcheck disable=SC2329
    first_master() {
      local m
      for m in "''${masters[@]}"; do
        if on "$m" true 2>/dev/null; then echo "$m"; return 0; fi
      done
      return 1
    }
    # shellcheck disable=SC2329
    node_address() {
      case "$1" in
        ${addressCases}
        *) echo "$1" ;;
      esac
    }
  '';
}
