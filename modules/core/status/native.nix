# The status page without Kubernetes: Gatus on the gateway's node
# (gateway.node), on localhost behind its Caddy
# (modules/nixos/native/gateway), only with a route (statusPage.exposure
# not "none"). It monitors every native app with a host at its node and
# port: localhost on the gateway's node, else the node's address.
{ lib }:

let
  nodes = import ../../../lib/nodes.nix { inherit lib; };
in
rec {
  name = "Gatus natively (apps at their nodes)";

  enable = { userVars, ... }: userVars.statusPage.enable && userVars.statusPage.exposure != "none";

  # Where the gateway's node reaches a native app (its Caddy's targets too).
  addressOf =
    { derived, userVars }:
    a:
    if a.node == derived.core.gateway.node then
      "127.0.0.1"
    else
      (nodes.byHostname userVars a.node).address or a.node;

  # By app name, ungrouped.
  monitored =
    {
      derived,
      nixidy,
      userVars,
    }:
    map (a: {
      app = a.name;
      inherit (a) host;
      group = null;
      target = "${addressOf { inherit derived userVars; } a}:${toString a.port}";
    }) (lib.filter (a: a.host != null) (lib.attrValues nixidy.nixlab.nativeApps));

  web = {
    address = "127.0.0.1";
    port = 8099;
  };
  header = null;
}
