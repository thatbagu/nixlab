# nixlab ca [--out <file>]: the lab's own certificate authority's public
# certificate (the internal CA: no Cloudflare), to trust on your devices,
# fetched over SSH as nixlab status reaches the lab (tools/nodes/cluster.nix):
# - on Kubernetes, ca.crt of cert-manager's homelab-ca Secret, from the
#   first master that answers (only that key: the Secret's private key is
#   never read);
# - without Kubernetes, the gateway's Caddy's root certificate, on its node.
# Printed (PEM), or saved with --out; its SHA-256 fingerprint goes to stderr
# either way, to compare with what a device shows (the lab's page,
# https://ca.<domain>, serves the same certificate).
{
  pkgs,
  lib,
  vars,
  mkTool,
  # Reaching the nodes and the cluster (tools/nodes/cluster.nix, built once
  # by tools/default.nix: shared with backup, restore, logs and status).
  cluster,
  ...
}:

let
  d = vars._nixlab.derived;
  # Where the certificate is, and how to read it there.
  remote =
    if d.kube then
      "export KUBECONFIG=${cluster.kubeconfig}; kubectl -n ${d.namespaces.dns} get secret homelab-ca -o jsonpath='{.data.ca\\.crt}' | base64 -d"
    else
      "sudo cat /var/lib/caddy/.local/share/caddy/pki/authorities/local/root.crt";
  # Why there's nothing to fetch (null: there is).
  none =
    if d.cloudflare then
      "Your lab's certificates are Let's Encrypt's (cloudflare.enable): your devices trust them already, there's no CA of your own to install."
    else if d.kube && !d.layers.certManager then
      "Your lab has no HTTPS (certManager.enable = false): no CA to install."
    else if !d.kube && d.core.gateway.node == null then
      "Your lab has no nodes yet."
    else
      null;
  gatewayAddress =
    if d.core.gateway.address != null then d.core.gateway.address else "${d.core.gateway.node}.local";
  # Where to learn how to trust it.
  how =
    if d.webUis.ca.enable then
      "https://${d.webUis.ca.host}, or docs/services.md"
    else
      "docs/services.md";

  fetch = ''
    ${cluster.shell}

    ${
      if d.kube then
        ''
          [[ ''${#masters[@]} -gt 0 ]] || { echo "vars.nix has no master, so there's no cluster to reach: set master = true on a node (nodes.<name>.master)." >&2; exit 1; }
          host=$(first_master) || { echo "No master answered over SSH (''${masters[*]}): can't reach the cluster." >&2; exit 1; }
        ''
      else
        ''
          host=${lib.escapeShellArg gatewayAddress}
        ''
    }
    pem=$(on "$host" ${lib.escapeShellArg remote}) || pem=""
    # Exactly one certificate, and nothing else (never a key).
    if [[ $pem != "-----BEGIN CERTIFICATE-----"* ]] || [[ $pem == *"PRIVATE KEY"* ]] \
      || ! fingerprint=$(openssl x509 -noout -fingerprint -sha256 <<<"$pem" 2>/dev/null); then
      echo "Couldn't read the CA's certificate on $host${
        if d.kube then
          " (cert-manager's homelab-ca Secret: is cert-manager running? nixlab status)"
        else
          " (Caddy's internal CA: has the gateway served HTTPS yet?)"
      }." >&2
      exit 1
    fi
    if [[ -n "$out" ]]; then
      [[ $out == /* ]] || out="$NIXLAB_CALLER_DIR/$out"
      printf '%s\n' "$pem" > "$out"
      echo "Saved the CA's certificate to $out." >&2
    else
      printf '%s\n' "$pem"
    fi
    echo "SHA-256 fingerprint: ''${fingerprint#*=}" >&2
    echo "Trust it on your devices (how: ${how})." >&2
  '';
in
mkTool {
  name = "ca";
  runtimeInputs = with pkgs; [
    openssh
    openssl
    coreutils
  ];
  text = ''
    usage() { echo "usage: nixlab ca [--out <file>]" >&2; exit 2; }
    out=""
    while [[ $# -gt 0 ]]; do
      case "$1" in
        -o|--out) out=''${2:-}; [[ -n "$out" ]] || usage; shift 2 ;;
        *) usage ;;
      esac
    done
  ''
  + (
    if none != null then
      ''
        echo ${lib.escapeShellArg none} >&2
        [[ -z "$out" ]] || echo "Nothing saved to $out." >&2
      ''
    else
      fetch
  );
}
