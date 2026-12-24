# Power (docs/power.md):
# - UPS (vars.nix `ups`): the node with the UPS's USB cable runs NUT as the
#   primary, every other node watches it over the network. When the battery
#   runs low, the other nodes shut down first, then the UPS node, which then
#   tells the UPS to cut its output: machines set to "power on after AC
#   loss" start again by themselves when power returns.
# - Wake-on-LAN (vars.nix `nodes.<name>.wakeOnLan`): the node's network card
#   wakes on a magic packet. Masters wake those nodes when they boot (after a
#   power cut, or any time), and `nixlab wake` does it from your laptop.
# (Every shutdown is graceful for the cluster: see cluster/k3s.nix.)
{
  config,
  lib,
  nixlab,
  pkgs,
  hostname,
  userVars,
  nodeVars,
  ...
}:

let
  vars = userVars;
  node = nodeVars;
  # Typed, with their defaults (modules/vars/options.nix); a setting left
  # null is absent.
  ups = {
    node = null;
    shutdownAtCharge = null;
  }
  // vars.ups;
  # ups.node: the node's key in nodes, or its hostname.
  upsNode =
    let
      n = nixlab.nodes.byRef vars ups.node;
    in
    if n == null then { } else n;
  upsHere = ups.enable && (upsNode.hostname or ups.node) == hostname;
  upsHost = upsNode.address or "${upsNode.hostname or ups.node}.local";
  password = config.sops.secrets.ups_password.path;

  wakeable = lib.filter (n: n ? wakeOnLan && n.hostname != hostname) (lib.attrValues vars.nodes);
in
{
  config = lib.mkMerge [
    (lib.mkIf ups.enable {
      sops.secrets.ups_password = { };
      power.ups = {
        enable = true;
        mode = if upsHere then "netserver" else "netclient";
        upsmon.monitor.ups = {
          system = if upsHere then "ups@localhost" else "ups@${upsHost}";
          user = "nixlab";
          passwordFile = password;
          type = if upsHere then "primary" else "secondary";
        };
      };
    })

    (lib.mkIf upsHere {
      power.ups = {
        ups.ups = {
          inherit (ups) driver port;
          description = "nixlab UPS";
          directives = lib.optionals (ups.shutdownAtCharge != null) [
            "ignorelb"
            "override.battery.charge.low = ${toString ups.shutdownAtCharge}"
          ];
        };
        upsd.listen = [ { address = "0.0.0.0"; } ];
        users.nixlab = {
          passwordFile = password;
          upsmon = "primary";
        };
      };
      # The other nodes watch it from the LAN (NUT's port; it needs the password).
      # lib.mkOrder (config.nixlab.order.extras + 1): explicit merge order
      # (lib/helpers/order.nix, given as a config option: lib/build/mk-nixlab.nix)
      # for extraInputRules, written from several files; this one runs
      # first.
      networking.firewall.extraInputRules = lib.mkOrder (config.nixlab.order.extras + 1) ''
        ip saddr ${vars.lan.subnet} tcp dport 3493 accept
      '';
    })

    (lib.mkIf (node ? wakeOnLan) {
      networking.interfaces.${node.wakeOnLan.interface}.wakeOnLan.enable = true;
    })

    (lib.mkIf (node.master && wakeable != [ ]) {
      systemd.services.nixlab-wake-nodes = {
        description = "Wake the other nodes (Wake-on-LAN)";
        wants = [ "network-online.target" ];
        after = [ "network-online.target" ];
        wantedBy = [ "multi-user.target" ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
        };
        script = lib.concatMapStrings (n: ''
          ${pkgs.wakeonlan}/bin/wakeonlan ${n.wakeOnLan.mac} >/dev/null && echo "woke ${n.hostname}"
        '') wakeable;
      };
    })
  ];
}
