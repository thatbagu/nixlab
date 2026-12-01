# The tunnel to a VPS (vars.nix tunnel): for a lab behind CGNAT, where no
# port can be opened at home. A rathole client connects out to the VPS
# (tunnel.server) and carries its ports 443 and 80 to the gateway: from the
# (first) master to MetalLB's address with Kubernetes; without, from the
# gateway's node (gateway.node) to its own Caddy. TLS passes through
# untouched, so the lab's own certificates are served. The VPS's side:
# nixlab.nixosModules.tunnel-server (./server.nix), with the same token
# (nixlab secrets get tunnel_token).
{
  lib,
  nixlab,
  config,
  hostname,
  userVars,
  derived,
  secretsDir ? null,
  ...
}:

let
  cfg = userVars.tunnel;
  masters = nixlab.nodes.masters userVars;
  # With Kubernetes, on the first master; without, on the gateway's node
  # (gateway.node), where Caddy is.
  runsOn = if derived.kube then (lib.head masters).hostname else derived.core.gateway.node;
  here = cfg.enable && masters != [ ] && runsOn == hostname && secretsDir != null;
  gateway = if derived.kube then derived.ipPools.nginxExternal else "127.0.0.1";
  ports = {
    https = 443;
    http = 80;
  };
in
{
  config = lib.mkIf here {
    services.rathole = {
      enable = true;
      role = "client";
      settings.client = {
        remote_addr = cfg.server;
        services = lib.mapAttrs (_: port: { local_addr = "${gateway}:${toString port}"; }) ports;
      };
      # The token, merged in at start (never in the store).
      credentialsFile = config.sops.templates."nixlab-tunnel.toml".path;
    };
    sops.secrets.nixlab-tunnel-token = {
      sopsFile = secretsDir + "/tunnel/tunnel.yaml";
      format = "yaml";
      key = "stringData/token";
    };
    sops.templates."nixlab-tunnel.toml".content = lib.concatMapStrings (s: ''
      [client.services.${s}]
      token = "${config.sops.placeholder.nixlab-tunnel-token}"
    '') (lib.attrNames ports);
  };
}
