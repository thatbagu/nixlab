# No Kubernetes: native apps behind Caddy, on one machine or two.
{
  expect,
  hostRefused,
  is,
  labs,
  lib,
  master,
  mkTestLab,
  nativeApp,
  refused,
  s3AppBackups,
  variants,
  whoamiNative,
}:

{
  # No Kubernetes on two machines: the master's gateway reaches the worker's
  # app, which takes its port from the master only; the master runs the
  # platform (VPN, monitoring of both nodes, the status page), the worker none.
  no-kubernetes-multi =
    let
      lab = labs.no-kubernetes-multi;
      m = lab.nixosConfigurations.tmaster.config;
      w = lab.nixosConfigurations.tworker.config;
      caddy = builtins.toJSON m.services.caddy.virtualHosts;
      targets = lib.concatMap (
        s: lib.concatMap (c: c.targets) (s.static_configs or [ ])
      ) m.services.prometheus.scrapeConfigs;
    in
    expect "no-kubernetes-multi" [
      (is (!m.services.k3s.enable && !w.services.k3s.enable) "no k3s on either machine")
      (is (lib.all
        (
          c:
          with c.services.openssh.settings;
          !PasswordAuthentication && !KbdInteractiveAuthentication && PermitRootLogin == "no"
        )
        [
          m
          w
        ]
      ) "SSH takes keys only without Kubernetes too")
      (is (
        lib.hasInfix "192.168.1.11:8081" caddy && lib.hasInfix "127.0.0.1:8080" caddy
      ) "the gateway (master) routes to the worker's app at its address, to its own on localhost")
      (is (
        w.virtualisation.oci-containers.containers ? echo
        && !(m.virtualisation.oci-containers.containers ? echo)
      ) "each app runs on its node")
      (is (lib.hasInfix "ip saddr 192.168.1.10 tcp dport 8081 accept" w.networking.firewall.extraInputRules) "the worker takes its app's port from the master only")
      (is
        (
          let
            # The worker's app alone, the master without its address.
            noAddress = mkTestLab {
              overrides = {
                kubernetes.enable = false;
                dns.enable = false;
                nodes.tworker.address = "192.168.1.11";
              };
              extraAppModules = [
                (
                  { nixlab, ... }:
                  nixlab.app {
                    name = "echo";
                    port = 8081;
                    image = "x";
                    runtime = "native";
                    node = "tworker";
                  }
                )
              ];
            };
            message = "nixlab.app echo: runs on tworker, behind the gateway on the first master, which needs a fixed address (nodes.tmaster.address): tworker lets the app's port in from there only";
            refusedOn =
              host:
              lib.any (
                a: !a.assertion && lib.hasInfix message a.message
              ) noAddress.nixosConfigurations.${host}.config.assertions;
          in
          noAddress.nixidyEnv.config.nixlab.nativeAppErrors == [ message ]
          && refusedOn "tworker"
          && refusedOn "tmaster"
          && lab.nixidyEnv.config.nixlab.nativeAppErrors == [ ]
          && lib.all (
            a: a.assertion || !lib.hasPrefix "nixlab: please fix your native apps" a.message
          ) w.assertions
        )
        "without Kubernetes, an app on another node needs the master's address: every node's build refuses"
      )
      (is (
        lib.hasInfix "ip saddr 192.168.1.10 tcp dport { 9100, 9633 } accept" w.networking.firewall.extraInputRules
        && w.services.prometheus.exporters.node.enable
      ) "the worker's exporters (node, SMART), scraped by the master only")
      (is (
        lib.elem "192.168.1.11:9100" targets && lib.elem "127.0.0.1:9100" targets
      ) "the master monitors both machines")
      (is (
        m.services.prometheus.enable && !w.services.prometheus.enable && !(w.services.caddy.enable or false)
      ) "the platform runs on the master, not the worker")
      (is (
        !(lib.hasInfix "192.168.1.0/24" w.networking.firewall.extraInputRules)
      ) "the worker's exporters aren't open to the LAN (only the master scrapes them)")
      (is (lib.hasInfix "ip saddr 192.168.1.0/24 tcp dport { 9100, 9633 } accept"
        (mkTestLab {
          overrides = {
            kubernetes.enable = false;
            dns.enable = false;
            monitoring.enable = true;
          };
        }).nixosConfigurations.tworker.config.networking.firewall.extraInputRules
      ) "without Kubernetes, a master without a fixed address still scrapes the others (from the LAN)")
      # With Kubernetes, Prometheus' scrapes arrive from any node's address:
      # those only, or the LAN when a node has none (mDNS).
      (is (
        let
          c =
            (mkTestLab {
              overrides = {
                monitoring.enable = true;
                nodes.tmaster.address = "192.168.1.10";
                nodes.tworker.address = "192.168.1.11";
              };
            }).nixosConfigurations.tworker.config.networking.firewall.extraInputRules;
        in
        lib.hasInfix "ip saddr { 192.168.1.10, 192.168.1.11 } tcp dport { 9100, 9633 } accept" c
        && !(lib.hasInfix "192.168.1.0/24" c)
      ) "Kubernetes: the exporters take the nodes' addresses only")
      (is (lib.hasInfix "ip saddr { 192.168.1.0/24 } tcp dport { 9100, 9633 } accept"
        (mkTestLab { overrides.monitoring.enable = true; })
        .nixosConfigurations.tworker.config.networking.firewall.extraInputRules
      ) "Kubernetes, nodes without fixed addresses: the LAN, as before")
    ];

  # Moving a native app between these same two machines (apps.<name>.node
  # changed, no Kubernetes at all): the same handover as a runtime switch
  # (modules/apps/handover, modules/nixos/native/apps handover.nix),
  # detected end to end through the catalog/app render, not only
  # script.nix's own marker (tests/unit/handover.nix handover-move,
  # handover-scripts). tests/vm/native-move.nix runs it for real.
  no-kubernetes-multi-move =
    let
      # labs.no-kubernetes-multi itself has no per-app backups on (most of
      # tests/unit/ builds on it as is): its own lab here, with them
      # (s3AppBackups), since moving needs them, same as a runtime switch.
      # Its apps also need a native volume (handover/app.nix entryOf: no
      # entry at all without one), unlike the shared variant's, which have
      # none.
      withVolume = {
        volumes.data = {
          size = "1Gi";
          native = "/data";
        };
      };
      withBackups = lib.recursiveUpdate variants.no-kubernetes-multi {
        overrides.backups = s3AppBackups;
        extraAppModules = [
          (whoamiNative withVolume)
          (
            { nixlab, ... }:
            nativeApp nixlab "echo" 8081 (
              {
                node = "tworker";
                env.WHOAMI_PORT_NUMBER = 8081;
              }
              // withVolume
            )
          )
        ];
      };
      # Before: whoami on tmaster.
      lab = mkTestLab withBackups;
      # After: moved to tworker.
      moved = mkTestLab (
        lib.recursiveUpdate withBackups {
          extraAppModules = [
            (whoamiNative (withVolume // { node = "tworker"; }))
            (
              { nixlab, ... }:
              nativeApp nixlab "echo" 8081 (
                {
                  node = "tworker";
                  env.WHOAMI_PORT_NUMBER = 8081;
                }
                // withVolume
              )
            )
          ];
        }
      );
      m = lab.nixosConfigurations.tmaster.config;
      w = lab.nixosConfigurations.tworker.config;
      m' = moved.nixosConfigurations.tmaster.config;
      w' = moved.nixosConfigurations.tworker.config;
    in
    expect "no-kubernetes-multi-move" [
      (is
        (
          m.systemd.services ? nixlab-handover-whoami && !(m.systemd.services ? nixlab-handover-retire-whoami)
        )
        "before the move: tmaster takes whoami over (it's assigned there), with no retire step for it there"
      )
      (is
        (
          !(w.systemd.services ? nixlab-handover-whoami)
          && w.systemd.services ? nixlab-handover-retire-whoami
          # lib.escapeShellArg leaves a plain word like this one
          # unquoted: the line reads place=tworker, not place='tworker'.
          && lib.hasInfix "place=tworker" w.systemd.services.nixlab-handover-retire-whoami.script
          && lib.hasInfix "handto=tmaster" w.systemd.services.nixlab-handover-retire-whoami.script
        )
        "and a retire-away check for it on tworker (it isn't assigned there, so nothing to take over): harmless, nothing there to hand over"
      )
      (is
        (
          w'.systemd.services ? nixlab-handover-whoami
          && !(w'.systemd.services ? nixlab-handover-retire-whoami)
          && lib.elem "podman-whoami.service" w'.systemd.services.nixlab-handover-whoami.requiredBy
          && lib.hasInfix "place=tworker" w'.systemd.services.nixlab-handover-whoami.script
        )
        "moved: tworker takes it over before its own unit starts, knowing its own place, with no retire-away check for it there any more"
      )
      (is (
        m'.systemd.services ? nixlab-handover-retire-whoami
        && !(m'.systemd.services ? nixlab-handover-whoami)
        && !(m'.systemd.services ? podman-whoami)
        && lib.hasInfix "place=tmaster" m'.systemd.services.nixlab-handover-retire-whoami.script
        && lib.hasInfix "handto=tworker" m'.systemd.services.nixlab-handover-retire-whoami.script
      ) "moved: tmaster hands its data over to tworker by name (handTo), and no longer runs it")
      (is (
        # echo never moves (always on tworker): every other native node
        # still gets its own retire-away check for it (it can't know an
        # app's history, only whether it's assigned here now), harmless
        # with nothing there to hand over - unaffected by whoami's move.
        (m.systemd.timers ? nixlab-handover-retire-echo)
        == (m'.systemd.timers ? nixlab-handover-retire-echo)
      ) "an app that didn't move keeps the same retire-away units either way")
    ];

  # No Kubernetes: native apps behind Caddy on the master.
  no-kubernetes =
    let
      m = master labs.no-kubernetes;
      cf = mkTestLab (lib.recursiveUpdate variants.no-kubernetes { overrides.cloudflare.enable = true; });
      mcf = master cf;
      internal = mkTestLab (
        lib.recursiveUpdate variants.no-kubernetes { overrides.cloudflare.enable = false; }
      );
      mi = master internal;
    in
    expect "no-kubernetes" [
      (is (!m.services.k3s.enable) "no k3s")
      (is (
        !(m.systemd.services ? argocd-bootstrap) && !(m.systemd.services ? nixlab-age-key)
      ) "no cluster setup on the master")
      (is (
        lib.hasInfix "reverse_proxy 127.0.0.1:8080"
          mi.services.caddy.virtualHosts."whoami.yourdomain.example.com".extraConfig
        &&
          lib.hasInfix "tls internal"
            mi.services.caddy.virtualHosts."whoami.yourdomain.example.com".extraConfig
      ) "Caddy serves the native app, with its internal CA")
      (is (
        mcf.services.caddy.virtualHosts."whoami.yourdomain.example.com".useACMEHost
        == "whoami.yourdomain.example.com"
        && mcf.security.acme.certs."whoami.yourdomain.example.com".dnsProvider == "cloudflare"
      ) "with Cloudflare: Let's Encrypt over DNS-01")
      (is (
        mcf.security.acme.defaults.email == "admin@yourdomain.example.com"
        &&
          (master (
            mkTestLab (
              lib.recursiveUpdate variants.no-kubernetes {
                overrides = {
                  cloudflare.enable = true;
                  acmeEmail = "me@example.org";
                };
              }
            )
          )).security.acme.defaults.email == "me@example.org"
      ) "the Let's Encrypt account's email: acmeEmail, else admin@<domain>")
      (is (
        m.virtualisation.oci-containers.containers.whoami.image == "docker.io/traefik/whoami:v1.11.0"
      ) "the app runs under Podman")
      (is (lib.elem 443 m.networking.firewall.allowedTCPPorts) "the gateway's ports are open")
      (is
        (
          let
            lab = mkTestLab (
              lib.recursiveUpdate variants.no-kubernetes {
                overrides.cloudflare.enable = true;
                extraAppModules = variants.no-kubernetes.extraAppModules ++ [
                  (
                    { nixlab, ... }:
                    {
                      imports = map (a: nativeApp nixlab a.name 8090 a) [
                        {
                          name = "open";
                          exposure = "public";
                          port = 8091;
                        }
                        {
                          name = "hidden";
                          exposure = "none";
                          port = 8092;
                        }
                      ];
                    }
                  )
                ];
              }
            );
            c = master lab;
            vh = c.services.caddy.virtualHosts;
            sc = c.systemd.services.nixlab-ddns.script;
          in
          lib.hasInfix "@outside not remote_ip 192.168.1.0/24 10.0.100.0/24 127.0.0.1/8 ::1"
            vh."whoami.yourdomain.example.com".extraConfig
          && lib.hasInfix "respond @outside 403" vh."whoami.yourdomain.example.com".extraConfig
          && !(lib.hasInfix "remote_ip" vh."open.yourdomain.example.com".extraConfig)
          && !(vh ? "hidden.yourdomain.example.com")
          && !(c.security.acme.certs ? "hidden.yourdomain.example.com")
          && lib.hasInfix ''"open.yourdomain.example.com" false'' sc
          && !(lib.hasInfix "whoami.yourdomain" sc)
          && !(lib.hasInfix "hidden.yourdomain" sc)
        )
        "exposure: lan apps answer only the LAN, the VPN and the machine (403 otherwise; no global IPv6), public ones anyone; DDNS only for public ones; none: no route"
      )
      (is (hostRefused (
        master (
          mkTestLab (
            lib.recursiveUpdate variants.no-kubernetes {
              overrides.tunnel = {
                enable = true;
                server = "vps.example.com:2333";
              };
            }
          )
        )
      )) "exposure: the tunnel refuses lan apps (it hides the clients' addresses)")
      (is (refused (
        variants.no-kubernetes
        // {
          extraAppModules = [
            (
              { nixlab, ... }:
              nixlab.webApp {
                name = "kubeapp";
                image = "x";
                port = 80;
              }
            )
          ];
        }
      )) "a Kubernetes app is refused without Kubernetes")
      (is (
        let
          c = master (
            mkTestLab (
              lib.recursiveUpdate variants.no-kubernetes {
                overrides = {
                  statusPage.enable = true;
                  cloudflare.enable = false;
                };
              }
            )
          );
        in
        c.services.gatus.enable
        && (lib.head c.services.gatus.settings.endpoints).url == "http://127.0.0.1:8080/"
        && lib.elem "[CONNECTED] == true" (lib.head c.services.gatus.settings.endpoints).conditions
        &&
          lib.hasInfix "reverse_proxy 127.0.0.1:8099"
            c.services.caddy.virtualHosts."status.yourdomain.example.com".extraConfig
      ) "with statusPage.enable: Gatus at status.<domain>, a monitor per native app")
      (is (
        (master labs.default).services.k3s.enable && !((master labs.default).services.caddy.enable or false)
      ) "with Kubernetes (the default), nothing changes")
    ];

  # Without Kubernetes, DNS: DDNS for the VPN endpoint and pinned records,
  # and Pi-hole natively.
  no-kubernetes-dns = expect "no-kubernetes-dns" [
    (is
      (
        let
          c = master (
            mkTestLab (
              lib.recursiveUpdate variants.no-kubernetes {
                overrides = {
                  cloudflare.enable = true;
                  vpn.enable = true;
                  cloudflare.ddns.records = [
                    {
                      name = "pinned.yourdomain.example.com";
                      ip = "198.51.100.4";
                    }
                  ];
                };
              }
            )
          );
          s = c.systemd.services.nixlab-ddns;
        in
        lib.hasInfix ''update_record "$ZONE_ID_0" "vpn.yourdomain.example.com" false'' s.script
        && lib.hasInfix ''"pinned.yourdomain.example.com" false 198.51.100.4'' s.script
        && lib.hasInfix "curl -sf --connect-timeout 10 --max-time 30 --retry 2 https://api.ipify.org" s.script
        && s.serviceConfig.LoadCredential == "token:${c.sops.secrets.nixlab-cloudflare-token.path}"
        && c.systemd.timers.nixlab-ddns.timerConfig.OnUnitActiveSec == "5min"
      )
      "with Cloudflare: DDNS keeps the VPN's endpoint on your public IP, and a pinned record at its own address"
    )
    (is (
      let
        c = master (
          mkTestLab (
            lib.recursiveUpdate variants.no-kubernetes {
              overrides = {
                cloudflare = {
                  enable = true;
                  publicIp = "203.0.113.7";
                };
                vpn.enable = true;
              };
            }
          )
        );
        s = c.systemd.services.nixlab-ddns.script;
      in
      lib.hasInfix "CURRENT_IP=203.0.113.7" s
      && !(lib.hasInfix "ipify" s)
      && c.systemd.timers.nixlab-ddns.timerConfig.OnUnitActiveSec == "60min"
    ) "cloudflare.publicIp: the records at the static IP, no lookups, checked hourly")
    (is (
      !(
        (master (
          mkTestLab (
            lib.recursiveUpdate variants.no-kubernetes {
              overrides = {
                cloudflare = {
                  enable = true;
                  ddns.enable = false;
                };
                vpn.enable = true;
              };
            }
          )
        )).systemd.services
          ? nixlab-ddns
      )
    ) "cloudflare.ddns.enable = false: no DDNS (natively)")
    (is (
      let
        p = mkTestLab (lib.recursiveUpdate variants.no-kubernetes { overrides.dns.enable = true; });
        c = master p;
      in
      c.services.pihole-ftl.enable
      && lib.elem "192.168.1.10 whoami.yourdomain.example.com" c.services.pihole-ftl.settings.dns.hosts
    ) "with dns.enable: Pi-hole natively, the app's name pointing at the gateway")
    (is (
      let
        c = master (
          mkTestLab (lib.recursiveUpdate variants.no-kubernetes { overrides.dns.enable = true; })
        );
      in
      lib.hasInfix "stevenblack-blocklist" c.systemd.services.nixlab-pihole-blocklist.script
      && c.services.pihole-ftl.lists == [ ]
    ) "...with Steven Black's blocklist, loaded by nixlab (not the module's broken list loading)")
    (is
      (
        let
          c = master (
            mkTestLab (lib.recursiveUpdate variants.no-kubernetes { overrides.dns.enable = true; })
          );
          inherit (c.systemd.services.nixlab-pihole-blocklist) script;
          ready = lib.head (lib.splitString "pi.hole" script);
        in
        c.systemd.services.pihole-ftl.serviceConfig.Type == "simple"
        && lib.hasInfix "pi.hole" script
        && !(lib.hasInfix " -g" ready)
        && !(lib.hasInfix "RTMIN" script)
      )
      "...loaded once FTL answers DNS (it has no readiness signal), without re-sending FTL's reload signal"
    )
    (is (
      !((master (
        mkTestLab (lib.recursiveUpdate variants.no-kubernetes { overrides.dns.enable = false; })
      )).services.pihole-ftl.enable or false
      )
    ) "dns.enable = false: no Pi-hole")
  ];

}
