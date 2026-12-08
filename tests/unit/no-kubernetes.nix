# No Kubernetes: native apps behind Caddy, on one machine or two.
{
  expect,
  is,
  labs,
  lib,
  master,
  mkTestLab,
  refused,
  variants,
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
      (is (lib.hasInfix "-s 192.168.1.10 --dport 8081 -j nixos-fw-accept" w.networking.firewall.extraCommands) "the worker takes its app's port from the master only")
      (is
        (
          let
            # The worker's app alone, the master without its address.
            noAddress = mkTestLab {
              overrides = {
                kubernetes.enable = false;
                pihole.enable = false;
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
        lib.hasInfix "-s 192.168.1.10 -m multiport --dports 9100,9633 -j nixos-fw-accept" w.networking.firewall.extraCommands
        && w.services.prometheus.exporters.node.enable
      ) "the worker's exporters (node, SMART), scraped by the master only")
      (is (
        lib.elem "192.168.1.11:9100" targets && lib.elem "127.0.0.1:9100" targets
      ) "the master monitors both machines")
      (is (
        m.services.prometheus.enable && !w.services.prometheus.enable && !(w.services.caddy.enable or false)
      ) "the platform runs on the master, not the worker")
      (is (
        !(lib.hasInfix "192.168.1.0/24 -m multiport --dports 9100,9633" w.networking.firewall.extraCommands)
      ) "the worker's exporters aren't open to the LAN (only the master scrapes them)")
      (is (lib.hasInfix "-s 192.168.1.0/24 -m multiport --dports 9100,9633"
        (mkTestLab {
          overrides = {
            kubernetes.enable = false;
            pihole.enable = false;
            monitoring.enable = true;
          };
        }).nixosConfigurations.tworker.config.networking.firewall.extraCommands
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
            }).nixosConfigurations.tworker.config.networking.firewall.extraCommands;
        in
        lib.hasInfix "-s 192.168.1.10 -m multiport --dports 9100,9633" c
        && lib.hasInfix "-s 192.168.1.11 -m multiport --dports 9100,9633" c
        && !(lib.hasInfix "192.168.1.0/24 -m multiport" c)
      ) "Kubernetes: the exporters take the nodes' addresses only")
      (is (lib.hasInfix "-s 192.168.1.0/24 -m multiport --dports 9100,9633"
        (mkTestLab { overrides.monitoring.enable = true; })
        .nixosConfigurations.tworker.config.networking.firewall.extraCommands
      ) "Kubernetes, nodes without fixed addresses: the LAN, as before")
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
                      imports =
                        map
                          (
                            a:
                            nixlab.app (
                              {
                                port = 8090;
                                image = "docker.io/traefik/whoami:v1.11.0";
                                runtime = "native";
                                node = "tmaster";
                              }
                              // a
                            )
                          )
                          [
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
      (is (
        !(builtins.tryEval
          (master (
            mkTestLab (
              lib.recursiveUpdate variants.no-kubernetes {
                overrides.tunnel = {
                  enable = true;
                  server = "vps.example.com:2333";
                };
              }
            )
          )).system.build.toplevel.drvPath
        ).success
      ) "exposure: the tunnel refuses lan apps (it hides the clients' addresses)")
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
        )).systemd.services ? nixlab-ddns
      )
    ) "cloudflare.ddns.enable = false: no DDNS (natively)")
    (is (
      let
        p = mkTestLab (lib.recursiveUpdate variants.no-kubernetes { overrides.pihole.enable = true; });
        c = master p;
      in
      c.services.pihole-ftl.enable
      && lib.elem "192.168.1.10 whoami.yourdomain.example.com" c.services.pihole-ftl.settings.dns.hosts
    ) "with pihole.enable: Pi-hole natively, the app's name pointing at the gateway")
    (is (
      let
        c = master (
          mkTestLab (lib.recursiveUpdate variants.no-kubernetes { overrides.pihole.enable = true; })
        );
      in
      lib.hasInfix "stevenblack-blocklist" c.systemd.services.nixlab-pihole-blocklist.script
      && c.services.pihole-ftl.lists == [ ]
    ) "...with Steven Black's blocklist, loaded by nixlab (not the module's broken list loading)")
    (is
      (
        let
          c = master (
            mkTestLab (lib.recursiveUpdate variants.no-kubernetes { overrides.pihole.enable = true; })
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
        mkTestLab (lib.recursiveUpdate variants.no-kubernetes { overrides.pihole.enable = false; })
      )).services.pihole-ftl.enable or false
      )
    ) "pihole.enable = false: no Pi-hole")
  ];

}
