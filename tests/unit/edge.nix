# The edge: its proxy, the Telegram proxy, DDNS and the tunnel to a VPS.
{
  expect,
  hasApp,
  is,
  labs,
  lib,
  master,
  mkTestLab,
  object,
  pkgs,
  renamedNodes,
  secretsScript,
  tools,
  variants,
}:

{
  # HAProxy accepts the edge proxy's configuration.
  haproxy-config = pkgs.runCommand "haproxy-config" { nativeBuildInputs = [ pkgs.haproxy ]; } ''
    for f in ${
      lib.concatMapStringsSep " " (
        lab:
        builtins.toFile "haproxy.cfg" (object lab "haproxy" "ConfigMap" "haproxy-config").data."haproxy.cfg"
      ) [ labs.edge ]
    }; do
      # The build sandbox has no /etc/resolv.conf (pods always do).
      sed 's/parse-resolv-conf/nameserver dns 127.0.0.1:53/' "$f" > haproxy.cfg
      haproxy -c -f haproxy.cfg
    done
    touch $out
  '';

  # The edge proxy, the Telegram proxy, DDNS records and the k3s tuning.
  edge =
    let
      cfg = (object labs.edge "haproxy" "ConfigMap" "haproxy-config").data."haproxy.cfg";
      gatewayService = lab: object lab "traefik" "Service" "traefik";
      gatewayArgs =
        lib.concatStringsSep " "
          (lib.head (object labs.edge "traefik" "Deployment" "traefik").spec.template.spec.containers).args;
      servicePorts = map (p: p.port) (object labs.edge "haproxy" "Service" "haproxy").spec.ports;
      ddns =
        lab:
        lib.head
          (object lab "cloudflare-ddns" "CronJob" "cloudflare-ddns")
          .spec.jobTemplate.spec.template.spec.containers;
      ddnsScript = lab: lib.concatStrings (ddns lab).args;
      flags = lab: node: lab.nixosConfigurations.${node}.config.services.k3s.extraFlags;
      example = (object labs.example-app "uptime-kuma" "Deployment" "uptime-kuma").spec.template.spec;
      proxyPod = app: (object labs.edge app "Deployment" app).spec.template.spec;
    in
    expect "edge" [
      # Public DNS: public apps by DDNS, at the public IP; lan ones nowhere.
      (is (
        let
          sc = ddnsScript labs.exposure;
        in
        lib.hasInfix ''update_record "$ZONE_ID_0" "open.yourdomain.example.com" false'' sc
        && lib.hasInfix ''ZONE_ID_1=$(get_zone_id "example.org")'' sc
        && lib.hasInfix ''update_record "$ZONE_ID_1" "blog.example.org" false'' sc
        && !(lib.hasInfix "private.yourdomain" sc)
        && !(lib.hasInfix "nat.yourdomain" sc)
        && !(lib.hasInfix "hidden.yourdomain" sc)
      ) "DNS: public apps get a DDNS record at the public IP (in their zone), lan and hidden ones none")
      (is (
        let
          sc = ddnsScript (
            mkTestLab (
              variants.edge
              // {
                extraAppModules = [
                  (
                    { nixlab, ... }:
                    nixlab.webApp {
                      name = "www";
                      image = "docker.io/traefik/whoami:v1.11.0";
                      port = 80;
                      host = "www.example.org";
                    }
                  )
                ];
              }
            )
          );
        in
        lib.length (lib.splitString ''"www.example.org"'' sc) == 2
      ) "DNS: an app's record you also list in cloudflare.ddns.records is written once (yours)")
      (is
        (
          let
            values = app: labs.exposure.nixidyEnv.config.applications.${app}.helm.releases.${app}.values;
          in
          lib.elem "--annotation-filter=nixlab/public in (true)" (values "externaldns-cloudflare").extraArgs
          && !(lib.any (lib.hasPrefix "--annotation-filter") (
            (values "externaldns-pihole").extraArgs ++ (values "externaldns-pihole").args
          ))
        )
        "DNS: Cloudflare's ExternalDNS publishes only what opts in (nixlab's routes don't: public apps go by DDNS); Pi-hole's publishes every route"
      )
      (is (lib.all
        (
          app:
          !(proxyPod app).automountServiceAccountToken
          && !(lib.head (proxyPod app).containers).securityContext.allowPrivilegeEscalation
        )
        [
          "signal-proxy"
          "telegram-proxy"
        ]
      ) "the proxies: no Kubernetes API token, no privilege escalation")
      (is (
        builtins.match "docker\\.io/library/nginx:[0-9.]+-alpine@sha256:[0-9a-f]{64}" (lib.head (proxyPod "signal-proxy")
        .containers).image != null
      ) "the Signal proxy's image is pinned by version and digest (Renovate updates it)")
      (is (
        !hasApp labs.default.nixidyEnv "haproxy" && !hasApp labs.default.nixidyEnv "telegram-proxy"
      ) "default: no edge or Telegram proxy")
      (is ((gatewayService labs.default).spec.type == "LoadBalancer") "default: the gateway owns nginxIp")
      (is (
        hasApp labs.edge.nixidyEnv "haproxy" && hasApp labs.edge.nixidyEnv "telegram-proxy"
      ) "the Telegram proxy brings the edge proxy")
      (is ((gatewayService labs.edge).spec.type == "ClusterIP") "edge: the gateway is cluster-internal")
      (is (lib.hasInfix "--entryPoints.websecure.proxyProtocol.trustedIPs=10.42.0.0/16" gatewayArgs) "edge: the gateway takes the PROXY protocol from the pod network")
      (is (lib.hasInfix "send-proxy-v2" cfg) "edge: HAProxy sends it")
      (is
        (
          let
            crds =
              lab: app:
              map (o: o.metadata.name) (
                lib.filter (
                  o: o.kind == "CustomResourceDefinition"
                ) lab.nixidyEnv.config.applications.${app}.objects
              );
            wanted = [
              "gatewayclasses.gateway.networking.k8s.io"
              "gateways.gateway.networking.k8s.io"
              "httproutes.gateway.networking.k8s.io"
              "tlsroutes.gateway.networking.k8s.io"
              "referencegrants.gateway.networking.k8s.io"
            ];
          in
          lib.all (
            c:
            lib.elem c (crds labs.default "traefik") && lib.elem c (crds labs.cilium-gateway "cilium-gateway")
          ) wanted
        )
        "the Gateway API CRDs come with the gateway, Traefik's or Cilium's (Traefik's chart no longer has them)"
      )
      (is
        (
          let
            policy = object labs.edge "traefik" "NetworkPolicy" "traefik-from-edge-only";
            pod = (object labs.edge "traefik" "Deployment" "traefik").spec.template;
            containerPorts = map (p: p.containerPort) (lib.head pod.spec.containers).ports;
            haproxyPod = (object labs.edge "haproxy" "Deployment" "haproxy").spec.template.metadata.labels;
            rule = lib.head policy.spec.ingress;
          in
          pod.metadata.labels."app.kubernetes.io/name" == "traefik"
          && (lib.head rule.from).podSelector.matchLabels == { app = "haproxy"; }
          && haproxyPod.app == "haproxy"
          &&
            map (p: p.port) rule.ports == [
              8000
              8443
            ]
          && lib.all (p: lib.elem p containerPorts) [
            8000
            8443
            8080
            9100
          ]
          && (gatewayService labs.default) != null
          && object labs.default "traefik" "NetworkPolicy" "traefik-from-edge-only" == null
        )
        "edge: only HAProxy reaches the gateway's PROXY-protocol listeners (a pod can't claim another address); without the edge, no policy"
      )
      (is (
        lib.hasInfix "req.ssl_sni -m end .yourdomain.example.com" cfg
        && lib.hasInfix "req.ssl_sni -m str example.org" cfg
      ) "edge: your domains go to the gateway")
      (is
        (
          let
            l = mkTestLab (lib.recursiveUpdate variants.edge { overrides.apps.nextcloud.enable = true; });
          in
          lib.hasInfix "reject if { req.ssl_sni -i nextcloud.yourdomain.example.com }"
            (object l "haproxy" "ConfigMap" "haproxy-config").data."haproxy.cfg"
          && !lib.hasInfix "nextcloud" cfg
          && !lib.hasInfix "nextcloud" (ddnsScript l)
        )
        "edge: the catalog's Nextcloud (a vpn app) is refused like any vpn app; nothing of it without it, no public record for it"
      )
      (is (
        let
          l = mkTestLab {
            overrides = {
              edge.enable = true;
              sso.enable = true;
            };
          };
        in
        lib.hasInfix "reject if { req.ssl_sni -i auth.yourdomain.example.com }"
          (object l "haproxy" "ConfigMap" "haproxy-config").data."haproxy.cfg"
        && !lib.hasInfix "auth.yourdomain.example.com" cfg
      ) "edge: the single sign-on host (VPN-only) is refused too, when it's on")
      (is (lib.hasInfix "default_backend b_telegram" cfg) "edge: other TLS goes to the Telegram proxy")
      (is (lib.hasInfix "bind :22" cfg && lib.elem 22 servicePorts) "edge: TCP ports are forwarded")
      (is (
        lib.hasInfix "telegram_proxy_secret" (secretsScript labs.edge)
        && !lib.hasInfix "telegram_proxy_secret" (secretsScript labs.default)
      ) "the Telegram secret is pushed only with the proxy")
      (is (lib.hasInfix ''update_record "$ZONE_ID_0" "telegram.yourdomain.example.com" false'' (ddnsScript labs.edge)) "DDNS: telegram.<domain>")
      (is (lib.hasInfix ''ZONE_ID_1=$(get_zone_id "example.org")'' (ddnsScript labs.edge)) "DDNS: one lookup per zone")
      (is (
        lib.hasInfix ''update_record "$ZONE_ID_1" "example.org" true'' (ddnsScript labs.edge)
        && lib.hasInfix ''update_record "$ZONE_ID_1" "www.example.org" false'' (ddnsScript labs.edge)
      ) "DDNS: your records, in their zone")
      (is (lib.hasInfix ''update_record "$ZONE_ID_0" "extra.yourdomain.example.com" false'' (ddnsScript labs.edge)) "DDNS: a record under <domain> is in its zone")
      (is (lib.hasInfix "jq -e '.success'" (ddnsScript labs.default)) "DDNS: Cloudflare's replies are checked")
      (is (
        lib.hasInfix ''"vpn.yourdomain.example.com"'' (ddnsScript labs.default)
        && !lib.hasInfix "vpn.yourdomain.example.com" (
          ddnsScript (mkTestLab {
            overrides.vpn.enable = false;
          })
        )
      ) "DDNS: vpn.<domain> only with the VPN on")
      (is (
        let
          l = mkTestLab { overrides.cloudflare.publicIp = "203.0.113.7"; };
          j = object l "cloudflare-ddns" "CronJob" "cloudflare-ddns";
        in
        j.spec.schedule == "0 * * * *"
        && lib.hasInfix "CURRENT_IP=203.0.113.7" (ddnsScript l)
        && !(lib.hasInfix "ipify" (ddnsScript l))
      ) "cloudflare.publicIp: the records at the static IP, no lookups, checked hourly")
      (is (
        (object labs.default "cloudflare-ddns" "CronJob" "cloudflare-ddns").spec.schedule == "*/5 * * * *"
      ) "DDNS follows a changing IP every 5 minutes")
      (is (
        !hasApp (mkTestLab { overrides.cloudflare.ddns.enable = false; }).nixidyEnv "cloudflare-ddns"
      ) "cloudflare.ddns.enable = false: no DDNS")
      (is (
        lib.hasInfix "--node-label=node-role=master" (flags labs.default "tmaster")
        && lib.hasInfix "--node-label=node-role=worker" (flags labs.default "tworker")
      ) "nodes are labelled by role")
      (is (
        !lib.hasInfix "leader-elect" (flags labs.default "tmaster")
      ) "default: k3s' own leader election")
      (is (
        lib.hasInfix "--kube-controller-manager-arg=leader-elect-lease-duration=60s" (
          flags labs.edge "tmaster"
        )
        && !lib.hasInfix "leader-elect" (flags labs.edge "tworker")
      ) "leaderElection: masters only")
      (is (
        labs.edge.nixosConfigurations.tworker.config.systemd.services ? k3s-node-password
        && !(labs.default.nixosConfigurations.tworker.config.systemd.services ? k3s-node-password)
        && !(labs.edge.nixosConfigurations.tmaster.config.systemd.services ? k3s-node-password)
      ) "stableNodePasswords: workers only, opt-in")
      (is
        (
          lib.hasInfix "--dports 9100,9633" labs.monitoring.nixosConfigurations.tworker.config.networking.firewall.extraCommands
          && !(lib.hasInfix "9100" labs.default.nixosConfigurations.tworker.config.networking.firewall.extraCommands)
        )
        "monitoring: every node's exporters are reachable from the other nodes (here the LAN: no fixed addresses), only with monitoring"
      )
      # Workers turned into masters next to an existing one ("zmaster", sorted
      # last): it must stay the one that founds the cluster.
      (is
        (
          let
            node = h: a: {
              hostname = h;
              master = true;
              disk = "/dev/vda";
              tags = [ "homelab" ];
              address = "192.168.1.${a}";
            };
            lab =
              clusterInit:
              mkTestLab {
                replace.nodes = {
                  amaster = node "amaster" "11";
                  bmaster = node "bmaster" "12";
                  zmaster = node "zmaster" "13" // {
                    inherit clusterInit;
                  };
                };
              };
            k3s = l: n: l.nixosConfigurations.${n}.config.services.k3s;
            init = l: n: lib.hasInfix "--cluster-init" (k3s l n).extraFlags;
            withFlag = lab true;
            without = lab false;
          in
          init withFlag "zmaster"
          && !(init withFlag "amaster")
          && !(init withFlag "bmaster")
          && (k3s withFlag "amaster").serverAddr == "https://192.168.1.13:6443"
          && (k3s withFlag "bmaster").serverAddr == "https://192.168.1.13:6443"
          && init without "amaster"
          && (k3s without "zmaster").serverAddr == "https://192.168.1.11:6443"
          && withFlag.nixosConfigurations.zmaster.config.systemd.services.k3s.serviceConfig ? ExecCondition
          && lib.hasInfix "founder-guard" (
            toString withFlag.nixosConfigurations.zmaster.config.systemd.services.k3s.serviceConfig.ExecCondition
          )
          && !(withFlag.nixosConfigurations.amaster.config.systemd.services.k3s.serviceConfig ? ExecCondition)
        )
        "masters: clusterInit picks the master that founds the cluster; it refuses to found a second one while another answers"
      )
      (is
        (
          let
            node = h: {
              hostname = h;
              master = true;
              disk = "/dev/vda";
              tags = [ ];
            };

            c =
              (mkTestLab {
                replace.nodes = {
                  a = node "a" // {
                    address = "192.168.1.11";
                  };
                  b = node "b";
                  c = node "c" // {
                    address = "192.168.1.13";
                  };
                };
              }).nixosConfigurations;
          in
          lib.any (lib.hasInfix "give each its fixed address") c.b.config.warnings
          && !(lib.any (lib.hasInfix "fixed address") c.a.config.warnings)
        )
        "masters: with several, one without an address is warned about (joining by name needs DNS that may live in the cluster)"
      )
      (is (
        lib.hasInfix "flannel-iface"
          (mkTestLab { overrides.nodes.tworker.address = "192.168.1.2"; })
          .nixosConfigurations.tworker.config.systemd.services.k3s.preStart
        && !(lib.hasInfix "flannel-iface" labs.default.nixosConfigurations.tworker.config.systemd.services.k3s.preStart)
      ) "a node with an address carries pod traffic on that address' interface (not the default route's)")
      (is
        (
          let
            rule =
              lab:
              lib.findFirst (r: (r.alert or "") == "KubeJobFailed") null (
                lib.concatMap (g: g.rules) (object lab "monitoring" "PrometheusRule" "nixlab").spec.groups
              );
            full =
              labs.monitoring-full.nixidyEnv.config.applications.monitoring.helm.releases.kube-prometheus-stack.values;
          in
          rule labs.monitoring-full != null
          && lib.hasInfix "kube_cronjob_status_last_successful_time" (rule labs.monitoring-full).expr
          && full.defaultRules.disabled.KubeJobFailed
        )
        "monitoring (full): nixlab's KubeJobFailed, which forgets a scheduled job's failure once a later run succeeded, replaces the chart's"
      )
      (is (
        builtins.attrNames (removeAttrs tools ([ "nixlab" ] ++ map (c: c.name) tools.nixlab.commands))
        == [ ]
      ) "every tool is a nixlab command (tools/default.nix cliCommands)")
      (is (
        let
          pkgsOf =
            lab: map (p: p.name or "") lab.nixosConfigurations.tmaster.config.environment.systemPackages;
        in
        lib.elem "nixlab-longhorn-prune-backups" (pkgsOf labs.backups-s3)
        && !(lib.elem "nixlab-longhorn-prune-backups" (pkgsOf labs.default))
      ) "masters with Longhorn backups get nixlab-longhorn-prune-backups")
      (is
        (lib.all
          (
            n:
            lib.hasInfix "rm -rf /run/flannel /var/lib/cni"
              labs.default.nixosConfigurations.${n}.config.systemd.services.k3s.preStart
          )
          [
            "tmaster"
            "tworker"
          ]
        )
        "k3s starting without its state clears an old cluster's pod network leftovers (else the first pods get unroutable addresses)"
      )
      (is (
        let
          flags = (master labs.default).services.k3s.extraFlags;
        in
        lib.hasInfix "--kube-apiserver-arg=default-not-ready-toleration-seconds=60" flags
        && lib.hasInfix "--kube-apiserver-arg=default-unreachable-toleration-seconds=60" flags
      ) "pods leave a dead node after a minute, not Kubernetes' five")
      (is (
        let
          node = h: {
            hostname = h;
            master = true;
            disk = "/dev/vda";
            tags = [ ];
            clusterInit = true;
          };
        in
        !(builtins.tryEval
          (mkTestLab {
            replace.nodes = {
              a = node "a";
              b = node "b";
              c = node "c";
            };
          }).nixosConfigurations.a.config.system.build.toplevel.drvPath
        ).success
      ) "masters: clusterInit on more than one is refused")
      (is (lib.hasInfix "sync -f /boot/" labs.default.nixosConfigurations.tworker.config.boot.loader.grub.extraInstallCommands) "the boot menu is flushed to disk right after an upgrade writes it (a power cut then boots the new system)")
      (is
        (
          let
            fw =
              (mkTestLab {
                overrides.lan = {
                  subnet = "192.168.50.0/24";
                  restrictClusterPorts = true;
                };
              }).nixosConfigurations.tworker.config.networking.firewall;
          in
          !(lib.elem 10250 fw.allowedTCPPorts)
          && !(lib.elem 8472 fw.allowedUDPPorts)
          && lib.elem 22 fw.allowedTCPPorts
          && lib.hasInfix "-s 192.168.50.0/24 -p udp -m multiport --dports 8472,7946,30000:32767" fw.extraCommands
          && lib.hasInfix "-s 192.168.50.0/24 -p tcp -m multiport --dports 6443,10250,7946,30000:32767" fw.extraCommands
        )
        "firewall: with lan.restrictClusterPorts, the cluster's ports (VXLAN, kubelet, API, NodePorts) answer only lan.subnet"
      )
      (is
        (
          let
            fw =
              (mkTestLab {
                overrides.lan = {
                  subnet = "192.168.50.0/24";
                  restrictClusterPorts = true;
                };
              }).nixosConfigurations.tworker.config.networking.firewall;
            jump =
              p:
              "iptables -w -t mangle -I FORWARD -p ${p} -m conntrack --ctstate DNAT --ctdir ORIGINAL --ctorigdstport 30000:32767 -j nixlab-nodeports";
          in
          lib.hasInfix (jump "tcp") fw.extraCommands
          && lib.hasInfix (jump "udp") fw.extraCommands
          && lib.hasInfix "iptables -w -t mangle -A nixlab-nodeports -s 192.168.50.0/24 -j RETURN\niptables -w -t mangle -A nixlab-nodeports -s 10.42.0.0/16 -j RETURN\niptables -w -t mangle -A nixlab-nodeports -j DROP" fw.extraCommands
          && !lib.hasInfix "-I FORWARD" labs.default.nixosConfigurations.tworker.config.networking.firewall.extraCommands
          && lib.hasInfix "-X nixlab-nodeports" labs.default.nixosConfigurations.tworker.config.networking.firewall.extraCommands
        )
        "firewall: NodePorts (DNATed: FORWARD, not input) too, from lan.subnet and the pod network only; without the setting, a left-over rule is removed"
      )
      (is
        (
          let
            lbServices =
              lab:
              lib.filter (o: o.kind == "Service" && (o.spec.type or "") == "LoadBalancer") (
                lib.concatLists (lib.attrValues lab.nixidyEnv.config.build._transformedObjects)
              );
            names = lab: map (o: o.metadata.name) (lbServices lab);
          in
          lib.all (n: lib.elem n (names labs.default)) [
            "traefik"
            "wireguard"
            "pihole-dns-tcp"
            "pihole-dns-udp"
          ]
          && lib.all (o: !o.spec.allocateLoadBalancerNodePorts) (lbServices labs.default)
          && lib.all (o: !o.spec.allocateLoadBalancerNodePorts) (lbServices labs.cilium)
          && lib.elem "haproxy" (names labs.edge)
          && lib.all (o: !o.spec.allocateLoadBalancerNodePorts) (lbServices labs.edge)
          && lbServices labs.single != [ ]
          && lib.all (o: !(o.spec ? allocateLoadBalancerNodePorts)) (lbServices labs.single)
        )
        "nixlab's LoadBalancer Services have no NodePorts with MetalLB or Cilium (k3s' servicelb, on one machine, needs them)"
      )
      (is (
        let
          fw = labs.default.nixosConfigurations.tworker.config.networking.firewall;
        in
        lib.elem 8472 fw.allowedUDPPorts && lib.elem 10250 fw.allowedTCPPorts
      ) "firewall: by default they stay open (the template's lan.subnet is only an example)")
      (is
        (
          let
            c = (mkTestLab renamedNodes).nixosConfigurations;
          in
          c.master.config.networking.hostName == "mymaster"
          && c.master.config.boot.initrd.luks.devices ? crypted
          && c.master.config.system.build.toplevel.drvPath != ""
          && c.worker1.config.system.build.toplevel.drvPath != ""
        )
        "nodes whose names differ from their hostnames (the template's example) build, encryption included"
      )
      (is (
        labs.default.nixosConfigurations.tmaster.config.systemd.timers ? nixlab-gc-failed-pods
        && !(labs.default.nixosConfigurations.tworker.config.systemd.timers ? nixlab-gc-failed-pods)
      ) "masters clean up failed pods that were replaced, hourly")
      (is
        (
          let
            daemonSet =
              lab:
              lib.findFirst (
                o: o.kind == "DaemonSet" && lib.hasSuffix "node-exporter" o.metadata.name
              ) null lab.nixidyEnvs.homelab.config.applications.monitoring.objects;
            args = lab: lib.concatLists (map (c: c.args or [ ]) (daemonSet lab).spec.template.spec.containers);
            textfile =
              lab: lib.elem "--collector.textfile.directory=/host/root/var/lib/nixlab-metrics" (args lab);
            # The systemd collector, talking to the host's D-Bus.
            systemd =
              lab:
              lib.elem "--collector.systemd" (args lab)
              && lib.elem {
                name = "DBUS_SYSTEM_BUS_ADDRESS";
                value = "unix:path=/host/root/run/dbus/system_bus_socket";
              } (lib.concatMap (c: c.env or [ ]) (daemonSet lab).spec.template.spec.containers);
          in
          textfile labs.monitoring
          && textfile labs.monitoring-full
          && systemd labs.monitoring
          && systemd labs.monitoring-full
          && lib.any (lib.hasPrefix "--collector.filesystem.fs-types-exclude=") (args labs.monitoring-full)
          && labs.monitoring.nixosConfigurations.tworker.config.systemd.services.nixos-upgrade.serviceConfig
          ? ExecStopPost
          && !(
            labs.default.nixosConfigurations.tworker.config.systemd.services.nixos-upgrade.serviceConfig
            ? ExecStopPost
          )
        )
        "monitoring: each node's nightly-upgrade result and failed units reach node-exporter (both flavors, chart's excludes kept)"
      )
      (is (
        example.affinity.nodeAffinity.preferredDuringSchedulingIgnoredDuringExecution != [ ]
      ) "webApp prefers workers")
    ];

  # The NodePort guard's firewall lines run again on what an older nixlab or
  # a failed run left: a jump of another spec (before --ctdir), the chain
  # still there. A fake iptables keeps the mangle FORWARD rules in a file;
  # each run must leave exactly one jump per protocol and others' rules alone.
  nodeport-guard-rerun =
    let
      fw =
        (mkTestLab {
          overrides.lan = {
            subnet = "192.168.50.0/24";
            restrictClusterPorts = true;
          };
        }).nixosConfigurations.tworker.config.networking.firewall;
      fakeIptables = pkgs.writeShellScript "iptables" ''
        args="$*"
        case "$args" in
          "-w -t mangle -S FORWARD") echo "-P FORWARD ACCEPT"; cat "$RULES" ;;
          "-w -t mangle -D FORWARD "*)
            rule="-A ''${args#-w -t mangle -D }"
            grep -qxF -- "$rule" "$RULES" || exit 1
            grep -vxF -- "$rule" "$RULES" > "$RULES.new" || true
            mv "$RULES.new" "$RULES" ;;
          "-w -t mangle -I FORWARD "*) echo "-A ''${args#-w -t mangle -I }" >> "$RULES" ;;
          "-w -t mangle -X nixlab-nodeports")
            ! grep -q -- "-j nixlab-nodeports$" "$RULES" || exit 1
            rm -f "$CHAIN" ;;
          "-w -t mangle -N nixlab-nodeports") [ ! -e "$CHAIN" ] || exit 1; touch "$CHAIN" ;;
        esac
      '';
    in
    pkgs.runCommand "nodeport-guard-rerun" { } ''
      mkdir bin
      cp ${fakeIptables} bin/iptables
      cp ${fakeIptables} bin/ip6tables
      export PATH=$PWD/bin:$PATH RULES=$PWD/rules CHAIN=$PWD/chain
      touch "$CHAIN"
      cat > "$RULES" <<'EOF'
      -A FORWARD -p tcp -m conntrack --ctstate DNAT --ctorigdstport 30000:32767 -j nixlab-nodeports
      -A FORWARD -m comment --comment "kube-proxy" -j KUBE-FORWARD
      -A FORWARD -p udp -m conntrack --ctstate DNAT --ctorigdstport 30000:32767 --ctdir ORIGINAL -j nixlab-nodeports
      EOF
      sed -i 's/^ *//' "$RULES"
      for run in 1 2 3; do
        ${pkgs.runtimeShell} -e ${pkgs.writeText "extra-commands" fw.extraCommands}
        for p in tcp udp; do
          n=$(grep -c -- "-p $p .*-j nixlab-nodeports$" "$RULES" || true)
          [ "$n" = 1 ] || { echo "run $run: $n $p jumps"; cat "$RULES"; exit 1; }
        done
        grep -q -- "-j KUBE-FORWARD$" "$RULES" || { echo "run $run: removed another rule"; exit 1; }
        grep -q -- "--ctdir ORIGINAL" <(grep -- "-p tcp" "$RULES") || { echo "run $run: the old spec stayed"; exit 1; }
      done
      touch $out
    '';

  # With k3s running, the firewall's start and reload run NixOS' script
  # again when it fails or leaves chains other than the reference (built
  # where nothing else writes), up to 3 times, then fail; without k3s, the
  # script runs once, as it is. A fake iptables keeps the chains in files.
  firewall-retry =
    let
      unit = labs.default.nixosConfigurations.tworker.config.systemd.services.firewall.serviceConfig;
      words = cmd: lib.splitString " " (lib.removePrefix "@" cmd);
      retry = lib.head (words unit.ExecReload);
      fakeIptables = pkgs.writeShellScript "iptables" ''
        case "$*" in
          "-w -D INPUT -j "*) exit 1 ;;
          "-w -S "*) cat "$ST/$3" 2>/dev/null || { echo "iptables: No chain/target/match by that name." >&2; exit 1; } ;;
        esac
      '';
      # The reference's namespace: chains of its own.
      fakeUnshare = pkgs.writeShellScript "unshare" ''
        export ST=$ST.ref
        mkdir -p "$ST"
        shift
        exec "$@"
      '';
      good = pkgs.writeShellScript "good" ''
        echo "-A INPUT -j nixos-fw" > "$ST/INPUT"
        for c in nixos-fw nixos-fw-accept nixos-fw-log-refuse nixos-fw-refuse; do echo "-N $c" > "$ST/$c"; done
        echo "-A nixos-fw -p tcp -m tcp --dport 22 -j nixos-fw-accept" >> "$ST/nixos-fw"
      '';
      # Its first run loses a rule to another writer, then runs as built.
      flaky = pkgs.writeShellScript "flaky" ''
        echo x >> "$ST/calls"
        ${good}
        if [ "$(wc -l < "$ST/calls")" = 1 ]; then echo "-N nixos-fw" > "$ST/nixos-fw"; fi
      '';
      broken = pkgs.writeShellScript "broken" ''
        echo x >> "$ST/calls"
        exit 1
      '';
    in
    assert lib.hasSuffix "/bin/firewall-reload" (lib.elemAt (words unit.ExecReload) 2);
    assert lib.hasSuffix "/bin/firewall-start" (lib.last (words unit.ExecReload));
    assert lib.hasSuffix "/bin/firewall-start" (lib.elemAt (words unit.ExecStart) 2);
    assert lib.hasInfix "nixlab-firewall-retry" retry && lib.head (words unit.ExecStart) == retry;
    pkgs.runCommand "firewall-retry" { } ''
      mkdir bin
      cp ${fakeIptables} bin/iptables
      cp ${fakeUnshare} bin/unshare
      printf '#!${pkgs.runtimeShell}\necho "$K3S"\n' > bin/systemctl
      chmod +x bin/systemctl
      export PATH=$PWD/bin:$PATH ST=$PWD/state K3S=active
      calls() { wc -l < state/calls; }
      fresh() { rm -rf state state.ref; mkdir state; }

      fresh
      ${retry} ${flaky} ${good}
      [ "$(calls)" = 2 ] || { echo "a lost rule wasn't run again"; exit 1; }
      [ "$(cat state/nixos-fw | wc -l)" = 2 ]

      fresh
      if ${retry} ${broken} ${good}; then echo "a broken firewall passed"; exit 1; fi
      [ "$(calls)" = 3 ]

      fresh
      K3S=inactive ${retry} ${flaky} ${good}
      [ "$(calls)" = 1 ] || { echo "without k3s, the script should run once"; exit 1; }
      touch $out
    '';

  # The DDNS script run against a fake Cloudflare (a curl that answers from
  # the URL, and logs every change): a failed lookup creates nothing, a
  # changed proxied setting is updated, an unchanged record left alone, a
  # missing one created, and the run fails although the last record worked.
  ddns-script =
    let
      script = (import ../../lib/ddns.nix { inherit lib; }).script {
        tokenFile = "$TMPDIR/token";
        publicIp = "203.0.113.7";
        records = map (r: r // { zone = "example.org"; }) [
          {
            name = "lookup-fails.example.org";
            proxied = false;
          }
          {
            name = "now-proxied.example.org";
            proxied = true;
          }
          {
            name = "unchanged.example.org";
            proxied = false;
          }
          {
            name = "missing.example.org";
            proxied = false;
          }
        ];
      };
      fakeCurl = pkgs.writeShellScriptBin "curl" ''
        method=GET url= data=
        while [ $# -gt 0 ]; do
          case "$1" in
            -X) method=$2; shift ;;
            -d) data=$2; shift ;;
            -H) shift ;;
            https://*) url=$1 ;;
          esac
          shift
        done
        [ "$method" = GET ] || echo "$method $url $data" >> "$TMPDIR/changes"
        case "$method $url" in
          "GET "*"zones?name=example.org") echo '{"success":true,"result":[{"id":"z"}]}' ;;
          *"name=lookup-fails."*) exit 22 ;;
          *"name=now-proxied."*) echo '{"success":true,"result":[{"id":"r1","content":"203.0.113.7","proxied":false}]}' ;;
          *"name=unchanged."*) echo '{"success":true,"result":[{"id":"r2","content":"203.0.113.7","proxied":false}]}' ;;
          *"name=missing."*) echo '{"success":true,"result":[]}' ;;
          "POST "* | "PATCH "*) echo '{"success":true}' ;;
          *) exit 22 ;;
        esac
      '';
    in
    pkgs.runCommand "ddns-script"
      {
        nativeBuildInputs = [
          fakeCurl
          pkgs.jq
          pkgs.dash
        ];
        inherit script;
        passAsFile = [ "script" ];
      }
      ''
        echo token > $TMPDIR/token; touch $TMPDIR/changes
        if dash "$scriptPath"; then echo "a failed record must fail the run"; exit 1; fi
        cat $TMPDIR/changes
        grep -q 'PATCH .*/dns_records/r1 .*"proxied":true' $TMPDIR/changes || { echo "the proxied change wasn't applied"; exit 1; }
        grep -q 'POST .*"name":"missing.example.org"' $TMPDIR/changes || { echo "the missing record wasn't created"; exit 1; }
        ! grep -q 'lookup-fails\|/r2' $TMPDIR/changes || { echo "a failed lookup or an unchanged record was written"; exit 1; }
        [ "$(wc -l < $TMPDIR/changes)" = 2 ] || { echo "expected exactly two changes"; exit 1; }
        touch $out
      '';

  # The tunnel to a VPS: a rathole client on the master.
  tunnel =
    let
      m = master (mkTestLab {
        overrides.tunnel = {
          enable = true;
          server = "vps.example.com:2333";
        };
      });
    in
    expect "tunnel" [
      (is (
        m.services.rathole.enable
        && m.services.rathole.role == "client"
        && m.services.rathole.settings.client.remote_addr == "vps.example.com:2333"
      ) "the master connects out to the VPS")
      (is (
        m.services.rathole.settings.client.services.https.local_addr == "192.168.1.193:443"
      ) "with Kubernetes: the VPS's 443 reaches the gateway's address")
      (is (
        lib.hasInfix "[client.services.https]" m.sops.templates."nixlab-tunnel.toml".content
        && m.sops.secrets.nixlab-tunnel-token.key == "stringData/token"
      ) "the token from secrets/k8s, merged in at start (never in the store)")
      (is (!((master labs.default).services.rathole.enable or false)) "off by default")
    ];

}
