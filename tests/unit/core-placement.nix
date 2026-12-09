# Without Kubernetes, which node runs each core service: gateway.node
# (Caddy, the status page, DDNS, the tunnel), pihole.node, vpn.node and
# monitoring.node, by key or hostname, default the first master. What
# points at a service follows it: the DNS (clients', VPN clients'), Pi-hole's
# records (the gateway), the apps' firewalls (the gateway), the exporters'
# firewalls (monitoring).
{
  baseVars,
  expect,
  is,
  k8sVars,
  labs,
  lib,
  mkTestLab,
  mkTools,
  testLib,
  typeVars,
  variants,
}:

let
  domain = "yourdomain.example.com";
  # The two-machine lab without Kubernetes (tmaster .10, tworker .11: an app
  # on each, the VPN, monitoring, the status page), with these settings.
  placed =
    overrides:
    let
      lab = mkTestLab (lib.recursiveUpdate variants.no-kubernetes-multi { inherit overrides; });
    in
    {
      inherit lab;
      inherit (lab.vars._nixlab.derived) core;
      m = lab.nixosConfigurations.tmaster.config;
      w = lab.nixosConfigurations.tworker.config;
    };
  native = overrides: k8sVars ({ kubernetes.enable = false; } // overrides);
  errorsWith = overrides: (native overrides).errors;
  has = prefix: lib.any (lib.hasPrefix prefix);
  persisted = c: map (d: d.directory or d) c.environment.persistence."/persist".directories;
  caddy = c: c.services.caddy.enable or false;
  pihole = c: c.services.pihole-ftl.enable or false;
  targetsOf =
    c:
    lib.concatMap (
      s: lib.concatMap (x: x.targets) (s.static_configs or [ ])
    ) c.services.prometheus.scrapeConfigs;

  defaults = placed { };
  piholeOnWorker = placed {
    pihole = {
      enable = true;
      node = "tworker";
    };
  };
  gatewayOnWorker = placed {
    gateway.node = "tworker";
    pihole.enable = true;
    tunnel = {
      enable = true;
      server = "vps.example.com:2333";
    };
  };
  monitoringOnWorker = placed { monitoring.node = "tworker"; };
in
{
  core-placement = expect "core-placement" [
    # The defaults: every core service on the first master, as before.
    (is (
      defaults.core == {
        gateway = {
          node = "tmaster";
          address = "192.168.1.10";
        };
        pihole = {
          node = "tmaster";
          address = "192.168.1.10";
        };
        vpn = {
          node = "tmaster";
          address = "192.168.1.10";
        };
        monitoring = {
          node = "tmaster";
          address = "192.168.1.10";
        };
      }
    ) "by default, the first master runs every core service")
    (is (
      caddy defaults.m
      && !caddy defaults.w
      && defaults.m.services.prometheus.enable
      && !defaults.w.services.prometheus.enable
    ) "by default, the worker runs no core service")
    (is (
      defaults.core.pihole.node == "tmaster"
      && pihole defaults.m
      && !pihole defaults.w
      && defaults.lab.vars._nixlab.derived.vpn.dns == "10.0.100.1"
    ) "by default, Pi-hole on the first master, VPN clients' DNS at the VPN server's address")
    (is (lib.all (v: v.node == null) (
      lib.attrValues labs.default.vars._nixlab.derived.core
    )) "with Kubernetes, no core service has a node (k3s schedules them)")

    # Pi-hole on the worker: it runs there, the master doesn't; DNS follows.
    (is (
      pihole piholeOnWorker.w && !pihole piholeOnWorker.m
    ) "pihole.node: Pi-hole runs on the worker only")
    (is (
      caddy piholeOnWorker.m && !caddy piholeOnWorker.w
    ) "pihole.node: the gateway stays on the first master")
    (is (
      piholeOnWorker.core.pihole.address == "192.168.1.11"
      && piholeOnWorker.lab.vars._nixlab.derived.vpn.dns == "192.168.1.11"
    ) "pihole.node: clients' and VPN clients' DNS is the worker's address")
    (is (
      let
        inherit (piholeOnWorker.w.services.pihole-ftl.settings.dns) hosts;
      in
      lib.elem "192.168.1.10 whoami.${domain}" hosts && lib.elem "192.168.1.10 echo.${domain}" hosts
    ) "pihole.node: Pi-hole's records still point every app at the gateway (the master)")
    (is (
      lib.elem "/var/lib/pihole" (persisted piholeOnWorker.w)
      && !(lib.elem "/var/lib/pihole" (persisted piholeOnWorker.m))
    ) "pihole.node: Pi-hole's state is kept on its node")
    (is (
      (placed {
        pihole = {
          enable = true;
          node = "tworker";
        };
        vpn.node = "tworker";
      }).lab.vars._nixlab.derived.vpn.dns == "10.0.100.1"
    ) "Pi-hole and the VPN on one node: VPN clients' DNS at the VPN server's address")

    # The gateway on the worker: Caddy, the status page, the tunnel there;
    # the master's app lets the worker's address in.
    (is (
      caddy gatewayOnWorker.w
      && !caddy gatewayOnWorker.m
      && gatewayOnWorker.w.services.gatus.enable
      && !(gatewayOnWorker.m.services.gatus.enable or false)
    ) "gateway.node: Caddy and the status page run on the worker")
    (is (
      let
        c = builtins.toJSON gatewayOnWorker.w.services.caddy.virtualHosts;
      in
      lib.hasInfix "reverse_proxy 192.168.1.10:8080" c && lib.hasInfix "reverse_proxy 127.0.0.1:8081" c
    ) "gateway.node: the gateway reaches each app at its node (its own on localhost)")
    (is (
      lib.hasInfix "ip saddr 192.168.1.11 tcp dport 8080 accept" gatewayOnWorker.m.networking.firewall.extraInputRules
      && !(lib.hasInfix "dport 8081" gatewayOnWorker.w.networking.firewall.extraInputRules)
    ) "gateway.node: the master's app takes its port from the gateway (the worker) only")
    (is (
      let
        inherit (gatewayOnWorker.m.services.pihole-ftl.settings.dns) hosts;
      in
      pihole gatewayOnWorker.m && lib.elem "192.168.1.11 whoami.${domain}" hosts
    ) "gateway.node: Pi-hole (on the master) points every app at the gateway's node")
    (is (
      (gatewayOnWorker.w.services.rathole.enable or false)
      && !(gatewayOnWorker.m.services.rathole.enable or false)
    ) "gateway.node: the tunnel's client runs where Caddy is")
    (is (
      gatewayOnWorker.m.services.prometheus.enable
      && gatewayOnWorker.m.networking.wg-quick.interfaces ? wg0
    ) "gateway.node: monitoring and the VPN stay on the first master")

    # Monitoring on the worker: it scrapes both machines, and the master's
    # exporters let it in.
    (is (
      monitoringOnWorker.w.services.prometheus.enable && !monitoringOnWorker.m.services.prometheus.enable
    ) "monitoring.node: Prometheus runs on the worker only")
    (is (
      let
        t = targetsOf monitoringOnWorker.w;
      in
      lib.elem "192.168.1.10:9100" t && lib.elem "127.0.0.1:9100" t && lib.elem "192.168.1.10:9633" t
    ) "monitoring.node: it scrapes every node's exporters")
    (is (
      lib.hasInfix "ip saddr 192.168.1.11 tcp dport { 9100, 9633 } accept" monitoringOnWorker.m.networking.firewall.extraInputRules
      && !(lib.hasInfix "dport { 9100, 9633 }" monitoringOnWorker.w.networking.firewall.extraInputRules)
    ) "monitoring.node: the master's exporters take the monitoring node's address only")

    # Mistakes.
    (is (lib.all
      (
        s:
        lib.elem "${s}.node = \"nope\" isn't one of your nodes: use one of \"tmaster\", \"tworker\""
          (errorsWith {
            ${s}.node = "nope";
          })
      )
      [
        "gateway"
        "pihole"
        "vpn"
        "monitoring"
      ]
    ) "a node that isn't one of yours is refused, by the setting's name")
    (is (
      lib.elem
        "pihole.node: give tworker its fixed address (nodes.tworker.address): your devices (and VPN clients) use it as their DNS server"
        (errorsWith {
          pihole = {
            enable = true;
            node = "tworker";
          };
          nodes.tmaster.address = "192.168.1.10";
        })
      && !has "pihole.node" (errorsWith {
        pihole = {
          enable = true;
          node = "tworker";
        };
        nodes.tmaster.address = "192.168.1.10";
        nodes.tworker.address = "192.168.1.11";
      })
    ) "Pi-hole's node needs its fixed address")
    (is (
      has "gateway.node: give tworker its fixed address (nodes.tworker.address)" (errorsWith {
        gateway.node = "tworker";
      })
      && has "vpn.node: give tworker its fixed address (nodes.tworker.address)" (errorsWith {
        vpn = {
          enable = true;
          node = "tworker";
        };
      })
      && !has "monitoring.node" (errorsWith {
        monitoring = {
          enable = true;
          node = "tworker";
        };
      })
    ) "the gateway's and the VPN's nodes need their fixed addresses (monitoring's doesn't)")
    (is (has "pihole.node" (errorsWith {
      pihole.enable = true;
      gateway.node = "tworker";
      nodes.tworker.address = "192.168.1.11";
    })) "the gateway elsewhere: Pi-hole on the first master needs its address too")
    (is (
      let
        split = {
          vpn = {
            enable = true;
            node = "tworker";
          };
          statusPage = {
            enable = true;
            exposure = "vpn";
          };
          nodes.tworker.address = "192.168.1.11";
        };
      in
      has "statusPage: exposure = \"vpn\" without Kubernetes is served by the gateway's Caddy at the VPN server's address, so the VPN and the gateway must run on one node" (
        errorsWith split
      )
      && !has "statusPage: exposure" (errorsWith (split // { gateway.node = "tworker"; }))
    ) "VPN-only apps need the VPN and the gateway on one node")
    (is (
      lib.any (lib.hasPrefix "vars.nix: pihole.node only applies without Kubernetes")
        (typeVars { vars = lib.recursiveUpdate baseVars { pihole.node = "tworker"; }; }).warnings
      && !lib.any (lib.hasInfix "only applies without Kubernetes")
        (typeVars {
          vars = lib.recursiveUpdate baseVars {
            kubernetes.enable = false;
            pihole.node = "tworker";
          };
        }).warnings
    ) "with Kubernetes, a placement is ignored, with a warning")
  ];

  # nixlab status says where each core service runs, natively.
  tool-status-core = testLib.mkSandboxTest {
    name = "status-core";
    runtimeInputs = [
      (mkTools {
        vars = lib.recursiveUpdate baseVars (
          lib.recursiveUpdate variants.no-kubernetes-multi.overrides {
            pihole = {
              enable = true;
              node = "tworker";
            };
          }
        );
      }).status
    ];
    setup = "mkdir repo && cd repo && touch flake.nix vars.nix";
    steps = [
      {
        desc = "each core service and its node";
        succeed = "NIXLAB_SSH=false nixlab-status > out 2>&1 || true; cat out; grep -qE '^gateway \\(Caddy\\) +tmaster$' out && grep -qE '^Pi-hole +tworker$' out && grep -qE '^VPN \\(WireGuard\\) +tmaster$' out && grep -qE '^monitoring +tmaster$' out && grep -qE '^status page +tmaster$' out";
      }
    ];
  };
}
