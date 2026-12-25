# The checks across settings (`assertions`, which extraVarsModules add their
# own to, as in NixOS): every one that fails is a vars.nix mistake, and
# nothing renders or builds while there is one (lib/build/mk-nixlab.nix
# lists them all). Split from the old modules/vars/derived.nix (see
# default.nix); the per-topic check lists it assembles (vpnChecks,
# backupChecks, ...) live in common.nix, next to the topics that also
# report them as `<topic>.errors`.
{
  lib,
  config,
  nixlab,
  ...
}:

let
  common = import ./common.nix { inherit lib config nixlab; };
  inherit (common)
    mkOption
    types
    strs
    check
    failed
    need
    d
    nodes
    nodeNames
    nodesLib
    appOn
    backupChecks
    vpnChecks
    nodeChecks
    coreChecks
    ssoChecks
    webUiChecks
    ddnsChecks
    theSingleNode
    names
    ;
in
{
  options = {
    # (Each one only read for its assertion and message: no submodule to
    # evaluate per check.)
    assertions = mkOption {
      type = types.listOf types.raw;
      default = [ ];
      internal = true;
      description = "Checks across settings, each { assertion; message; }: when the assertion is false, the message (naming the setting) is a vars.nix mistake (_nixlab.derived.errors).";
    };
    warnings = mkOption {
      type = types.listOf types.str;
      default = [ ];
      internal = true;
      description = "Settings that work but likely don't do what you want: mkNixlab warns about each (modules/vars).";
    };
    _nixlab.derived = {
      errors = strs "Every vars.nix mistake nixlab can detect: the failed assertions (and, put first by modules/vars, the values of the wrong type). Nothing renders or builds while there is one.";
    };
  };

  config = {
    # The nightly upgrade reboots a node (a new kernel or initrd) only inside
    # rebootWindow: a node whose turn starts outside it won't reboot by
    # itself.
    warnings =
      let
        au = config.autoUpgrade;
        lower = nodesLib.minutesOf au.rebootWindow.lower;
        upper = nodesLib.minutesOf au.rebootWindow.upper;
        inside =
          m:
          if lower < upper then
            lower < m && m < upper
          # Across midnight.
          else
            m > lower || m < upper;
        pad = n: lib.fixedWidthString 2 "0" (toString n);
        clock = m: "${pad (m / 60)}:${pad (lib.mod m 60)}";
        outside = lib.filter (s: !inside s.minute) (
          lib.imap0 (i: n: {
            inherit (n) hostname;
            minute = nodesLib.upgradeStart config i;
          }) (nodesLib.upgradeOrder config)
        );
      in
      # The login in front of the web UIs lets in the admin group's VPN users.
      lib.optional (d.adminLogin.enable && d.adminLogin.emails == [ ])
        "the web UIs behind the login (${
          lib.concatStringsSep ", " (
            lib.mapAttrsToList (_: ui: ui.setting) (lib.filterAttrs (_: ui: ui.enable && ui.login) d.webUis)
          )
        }) let in the admin group's VPN users, and it has none: give yourself a VPN user in it (nixlab add-wg-user <name> --group admin)"
      # An admin's identity shared with a device outside the admin group:
      # left out of the login (it fails closed), so say why.
      ++ lib.optionals d.adminLogin.enable (
        lib.mapAttrsToList (
          id: users:
          "the login in front of the web UIs leaves out the single sign-on identity \"${id}\": it's shared by ${lib.concatStringsSep ", " users} (wireguardUsers.<name>.ssoUser, or the user's name), not all of them in the admin group, so none of them gets in. Give the admin devices an ssoUser of their own"
        ) d.adminLogin.sharedAdminIdentities
      )
      ++
        lib.optional (au.enable && au.mode == "nightly" && au.allowReboot && outside != [ ])
          "autoUpgrade: the nightly upgrade of ${
            lib.concatMapStringsSep ", " (s: "${s.hostname} (at ${clock s.minute})") outside
          } starts outside rebootWindow (${au.rebootWindow.lower} to ${au.rebootWindow.upper}): a node reboots for a new kernel only inside it, so ${
            if lib.length outside == 1 then "it doesn't reboot by itself" else "they don't reboot by themselves"
          }. A smaller spacingMinutes (now ${toString au.spacingMinutes}) or a wider rebootWindow fixes it.";
    assertions =
      backupChecks
      ++ vpnChecks
      ++ nodeChecks
      ++ (
        let
          cilium = d.networkStack == "cilium";
        in
        [
          (check (
            !(cilium && d.layers.metallb)
          ) "network.stack = \"cilium\": leave metallb off (Cilium gives services their addresses)")
          # Cilium hands out services' addresses from metallbPool (stacks/cilium/cilium-app.nix):
          # without one, no service gets an address. On one machine they are the
          # node's own address, which only k3s' load balancer (flannel's) serves.
          (check (!(cilium && d.single))
            "network.stack = \"cilium\" doesn't work with profile = \"single\": services are on the node's address, which Cilium's load balancer can't hand out. Use the default network stack (flannel) on one machine"
          )
          (check (!(cilium && !d.single && d.ipPools.metallb == ""))
            "network.stack = \"cilium\" needs metallbPool: Cilium gives services (gateway.address, dns.address, wireguardIp) their addresses from it"
          )
          (check (!(cilium && d.apiServer == null))
            "network.stack = \"cilium\" needs the first master's fixed address (nodes.<name>.address): Cilium replaces kube-proxy and reaches the API server there"
          )
          (check (
            d.gatewayImplementation != "cilium" || cilium
          ) "gateway.implementation = \"cilium\" needs network.stack = \"cilium\"")
          (check (!(d.gatewayImplementation == "cilium" && d.edge.enable))
            "edge.enable doesn't work with gateway.implementation = \"cilium\" (the edge proxy sends the PROXY protocol, which Cilium's gateway doesn't take)"
          )
        ]
      )
      ++ need "apps.signal-proxy" d.features.signalProxy [
        "ingress"
        "certManager"
      ]
      ++ [
        (check (
          !(appOn "signal-proxy") || d.cloudflare
        ) "apps.signal-proxy needs Cloudflare (cloudflare.enable): a public certificate and DNS name")
      ]
      # The identity single sign-on gives a VPN user (default: their name);
      # several devices may share one. Not an apps' local admin's name.
      ++ lib.mapAttrsToList (
        name: u:
        check (!(builtins.elem u.ssoUser d.sso.reservedUsers))
          "wireguardUsers.${name}.ssoUser = \"${toString u.ssoUser}\": that's the name apps give their local admin (${builtins.concatStringsSep ", " d.sso.reservedUsers}): pick another"
      ) config.wireguardUsers
      ++ need "backups.enable" config.backups.enable [ "longhorn" ]
      # What the selected provider needs on, its own (modules/core/sso/
      # default.nix `requires`: Dex, the VPN pod's own, needs vpn and
      # certManager; Authelia needs neither), not a provider-name special
      # case here.
      ++ need "sso.enable" d.features.sso (
        nixlab.interfaces.modules.core-sso.providers.${d.ssoProvider}.requires d
      )
      ++ ssoChecks
      ++ webUiChecks
      ++ need "edge.enable" d.edge.enable [ "ingress" ]
      ++ need "apps.telegram-proxy" d.features.telegramProxy [ "ingress" ]
      ++ need "statusPage.enable" d.features.statusPage [ "ingress" ]
      ++ lib.optionals d.single [
        (check (builtins.length nodes == 1)
          "profile = \"single\" is for one node: nodes has ${toString (builtins.length nodes)}. Use profile = \"cluster\", or keep one node"
        )
        (check (theSingleNode == null || theSingleNode.address != null)
          "profile = \"single\": give the node its fixed address (nodes.${theSingleNode.hostname}.address): every service is reached there"
        )
        (check (!d.edge.enable)
          "edge.enable needs its own address: not with profile = \"single\". Turn it off (edge.enable = false), or use profile = \"cluster\""
        )
        (check (
          !d.layers.metallb
        ) "profile = \"single\": leave metallb off (services are on the node's address)")
      ]
      # The services' fixed addresses, on several machines (on one, they're
      # the node's own: the checks above).
      ++ lib.optionals (!d.single) [
        (check (!((d.layers.ingress || (d.kube && config.tunnel.enable)) && config.gateway.address == null))
          (
            if d.layers.ingress then
              "gateway.address: give the gateway its address (from metallbPool): every app's HTTPS is reached there (and the tunnel forwards to it). Or turn the gateway off (ingress.enable = false)"
            else
              "gateway.address: give the gateway its address (from metallbPool): the tunnel forwards to it. Or turn the tunnel off (tunnel.enable = false)"
          )
        )
        (check (!(d.layers.dns && config.dns.address == null))
          "dns.address: give the DNS server its address (from metallbPool): your LAN's and the VPN's DNS server. Or turn it off (dns.enable = false)"
        )
        (check (!(d.layers.vpn && config.wireguardIp == null))
          "wireguardIp: give the VPN its address (from metallbPool): your router forwards WireGuard's port there. Or turn the VPN off (vpn.enable = false)"
        )
      ]
      ++ ddnsChecks
      # Both scripts that read the window (nixpkgs' and the gate's) take
      # lower == upper for a window across midnight: every minute but that one.
      ++ (
        let
          w = config.autoUpgrade.rebootWindow;
        in
        [
          (check (w.lower != w.upper)
            "autoUpgrade.rebootWindow: lower and upper are both \"${w.lower}\": give the window a length (it may cross midnight: lower = \"23:00\", upper = \"02:00\")"
          )
        ]
      )
      ++ [
        (check
          (
            !(config.monitoring.enable && config.monitoring.alerts.telegram.enable)
            || config.monitoring.alerts.telegram.chatId != 0
          )
          "monitoring.alerts.telegram: give it the chat's ID (chatId): message your bot, then open https://api.telegram.org/bot<token>/getUpdates"
        )
      ]
      ++ map (m: check false m) (d.exposure.errors "statusPage" config.statusPage.exposure)
      ++ (
        let
          ip = d.ipPools.lanGateway;
        in
        map
          (
            n:
            check (
              ip == null || n.ip != ip
            ) "lanGatewayIp (${ip}) is also ${n.name}: give the lan gateway an address of its own"
          )
          [
            {
              name = "gateway.address";
              ip = d.ipPools.gateway;
            }
            {
              name = "dns.address";
              ip = d.ipPools.dns;
            }
            {
              name = "wireguardIp";
              ip = d.ipPools.wireguard;
            }
          ]
      )
      ++ [
        (check (
          !config.ups.enable || d.isNode config.ups.node
        ) "ups.node must be the node the UPS is plugged into: one of ${nodeNames}")
        # (rathole needs somewhere to connect to.)
        (check (!config.tunnel.enable || config.tunnel.server != "")
          "tunnel.enable needs tunnel.server: the VPS's address and the tunnel's control port, like vps.example.com:2333"
        )
      ]
      # Another DNS provider's own settings (core/dns/: the apps whose Helm
      # values each one's overrides.<app> changes), for a lab that runs
      # another.
      ++ lib.concatLists (
        lib.mapAttrsToList (
          name: p:
          map (
            app:
            check (!(config.overrides ? ${app}))
              "overrides.${app} changes ${p.title}'s Helm values, but dns.provider = \"${d.dnsProvider}\" runs no ${p.title}: remove overrides.${app}, or set dns.provider = \"${name}\""
          ) p.overrides
        ) (removeAttrs nixlab.interfaces.modules.core-dns.providers [ d.dnsProvider ])
      )
      # Without Kubernetes, the DNS server points every app's name at the
      # gateway's node (the first master unless gateway.node says
      # otherwise, which has its own check below).
      ++ lib.optional (!d.kube && config.dns.enable && config.gateway.node == null) (
        let
          first = nodesLib.firstMaster config;
        in
        check (first == null || first.address != null)
          "dns.enable without Kubernetes: give the first master its fixed address (nodes.${first.hostname}.address): the DNS server points every app's name there"
      )
      ++ coreChecks
      ++ map (
        r: check (d.isNode r) "tailscale.routers: \"${r}\" isn't one of your nodes: use one of ${nodeNames}"
      ) config.tailscale.routers
      ++ (
        let
          inherit (config) nas;
          minDisks =
            {
              single = 1;
              mirror = 2;
              raidz1 = 3;
              raidz2 = 4;
            }
            .${nas.pool.layout} or 0;
        in
        lib.optionals nas.enable (
          [
            (check (d.isNode nas.node) "nas.node must be the node with the NAS disks: one of ${nodeNames}")
            (check (minDisks != 0) "nas.pool.layout must be single, mirror, raidz1 or raidz2")
            (check (minDisks == 0 || builtins.length nas.pool.disks >= minDisks)
              "nas.pool.layout = \"${nas.pool.layout}\" needs at least ${toString minDisks} disks in nas.pool.disks"
            )
          ]
          ++ lib.concatLists (
            lib.mapAttrsToList (
              name: s:
              map (
                u:
                check (builtins.elem u nas.users) "nas.shares.${name}: \"${u}\" isn't in nas.users: add it there, or remove it from the share"
              ) (s.users ++ s.readOnlyUsers)
            ) nas.shares
          )
          ++ map (
            u:
            check (
              names.isUnixName u && u != "root"
            ) "nas.users: \"${u}\" must be lowercase letters, digits and - (and not root)"
          ) nas.users
        )
      );

    _nixlab.derived = {
      errors = failed config.assertions;
    };
  };
}
