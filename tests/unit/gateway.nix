# The gateway (Traefik, Gateway API): routes, certificates, its health check,
# and the Caddy configurations.
{
  expect,
  hasApp,
  is,
  k8sVars,
  labs,
  lib,
  mkTestLab,
  object,
  pkgs,
  variants,
}:

{
  # The generated Caddy configurations parse (Caddy's own adapter).
  caddyfiles = pkgs.runCommand "caddyfiles" { nativeBuildInputs = [ pkgs.caddy ]; } ''
    export HOME=$TMPDIR
    for f in ${
      lib.concatMapStringsSep " "
        (
          lab:
          builtins.toFile "Caddyfile" (object lab "wireguard" "ConfigMap" "wireguard-config").data.Caddyfile
        )
        [
          labs.default
          labs.sso
          # vpn apps' sites next to Nextcloud's.
          labs.exposure
        ]
    }; do
      caddy adapt --config "$f" --adapter caddyfile >/dev/null
    done
    touch $out
  '';

  # The gateway (Traefik, Gateway API): listeners, routes, certificates.
  gateway =
    let
      gw = lab: object lab "traefik" "Gateway" "nixlab";
      listeners = lab: map (l: l.name) (gw lab).spec.listeners;
      route =
        lab: app: kind: name:
        (object lab app kind name).spec;
      example = route labs.example-app "uptime-kuma" "HTTPRoute" "uptime-kuma";
      xroute = name: object labs.exposure name "HTTPRoute" name;
      croute = name: object labs.cilium-gateway name "HTTPRoute" name;
      allowList = name: {
        type = "ExtensionRef";
        extensionRef = {
          group = "traefik.io";
          kind = "Middleware";
          name = "nixlab-lan-${name}";
        };
      };
    in
    expect "gateway" [
      # Exposure, with Traefik: lan routes through an allow-list.
      (is (
        (xroute "private").metadata.annotations."nixlab.dev/exposure" == "lan"
        && lib.elem (allowList "private") (lib.head (xroute "private").spec.rules).filters
      ) "exposure: a webApp is lan by default: its route says so and goes through the allow-list")
      (is (
        (object labs.exposure "private" "Middleware" "nixlab-lan-private").spec.ipAllowList.sourceRange == [
          "192.168.1.0/24"
          "10.42.0.0/16"
          "10.0.100.0/24"
        ]
        &&
          (object labs.exposure "private" "Middleware" "nixlab-lan-private").metadata.namespace == "private"
      ) "exposure: the allow-list (in the app's namespace) lets in the LAN, the pod network and the VPN")
      (is (
        (xroute "open").metadata.annotations."nixlab.dev/exposure" == "public"
        && !(lib.any (f: f.type == "ExtensionRef") ((lib.head (xroute "open").spec.rules).filters or [ ]))
        && object labs.exposure "open" "Middleware" "nixlab-lan-open" == null
      ) "exposure: a public route has no allow-list")
      (is (
        xroute "hidden" == null
        && !(lib.elem "https-hidden-yourdomain-example-com" (listeners labs.exposure))
        && object labs.exposure "hidden" "Deployment" "hidden" != null
      ) "exposure = \"none\": the app runs, without a route or a listener")
      (is (
        (xroute "site").metadata.annotations."nixlab.dev/exposure" == "public"
      ) "exposure: a host under edge.domains is public by default")
      (is (
        let
          r = object labs.exposure "nat" "HTTPRoute" "nat";
        in
        r.metadata.annotations."nixlab.dev/exposure" == "lan"
        && lib.elem (allowList "nat") (lib.head r.spec.rules).filters
      ) "exposure: a native app's route (with k3s) too")
      (is (
        (object labs.default "pihole" "HTTPRoute" "pihole").metadata.annotations."nixlab.dev/exposure"
        == "lan"
        &&
          (object labs.monitoring-full "monitoring" "HTTPRoute" "grafana")
          .metadata.annotations."nixlab.dev/exposure" == "lan"
      ) "exposure: Pi-hole's and Grafana's pages are lan")
      (is labs.default.nixidyEnv.config.applications.traefik.helm.releases.traefik.values.providers.kubernetesCRD.enabled "exposure: Traefik reads the allow-lists (its CRD provider is on with a lan route)")
      # The client's own address reaches the gateway.
      (is
        (lib.all
          (
            lab:
            (object lab "traefik" "Service" "traefik").spec.externalTrafficPolicy == "Local"
            && (object lab "traefik" "Service" "traefik").spec.type == "LoadBalancer"
          )
          [
            labs.default
            labs.cilium
          ]
        )
        "flannel with MetalLB, and Cilium: the gateway's LoadBalancer keeps the client's address (externalTrafficPolicy Local)"
      )
      (is
        (
          let
            svc = object labs.single "traefik" "Service" "traefik";
            ports =
              map (p: p.hostPort or null)
                (lib.head (object labs.single "traefik" "Deployment" "traefik").spec.template.spec.containers)
                .ports;
          in
          svc.spec.type == "ClusterIP"
          && lib.elem 80 ports
          && lib.elem 443 ports
          && (object labs.single "traefik" "Deployment" "traefik").spec.strategy.rollingUpdate.maxSurge == 0
        )
        "one machine with k3s' servicelb (which masquerades): Traefik on the node's ports 80 and 443 instead"
      )
      (is (
        !(builtins.tryEval
          (mkTestLab (
            variants.exposure
            // {
              overrides = variants.exposure.overrides // {
                metallb.enable = false;
              };
            }
          )).nixidyEnv.environmentPackage.drvPath
        ).success
      ) "exposure = \"lan\" is refused with servicelb on several nodes (it hides the clients' addresses)")
      (is (
        !(builtins.tryEval
          (mkTestLab (
            variants.exposure
            // {
              overrides = variants.exposure.overrides // {
                tunnel = {
                  enable = true;
                  server = "vps.example.com:2333";
                };
              };
            }
          )).nixidyEnv.environmentPackage.drvPath
        ).success
        && (builtins.tryEval
          (mkTestLab {
            overrides.tunnel = {
              enable = true;
              server = "vps.example.com:2333";
            };
          }).nixidyEnv.environmentPackage.drvPath
        ).success
      ) "the tunnel refuses lan apps (it hides the clients' addresses), not nixlab's own pages")
      # Cilium's gateway: lan routes on the lan Gateway, at its own address.
      (is
        (
          (lib.head (croute "private").spec.parentRefs).name == "nixlab-lan"
          && (lib.head (croute "open").spec.parentRefs).name == "nixlab"
          && !(lib.any (f: f.type == "ExtensionRef") (
            (lib.head (croute "private").spec.rules).filters or [ ]
          ))
          && object labs.cilium-gateway "private" "Middleware" "nixlab-lan-private" == null
        )
        "Cilium's gateway: a lan route attaches to the lan Gateway (no Traefik middleware), a public one to the main one"
      )
      (is
        (
          let
            lan = object labs.cilium-gateway "cilium-gateway" "Gateway" "nixlab-lan";
            main = object labs.cilium-gateway "cilium-gateway" "Gateway" "nixlab";
            names = g: map (l: l.name) g.spec.listeners;
          in
          lan.spec.gatewayClassName == "cilium-lan"
          &&
            lan.spec.addresses == [
              {
                type = "IPAddress";
                value = "192.168.1.195";
              }
            ]
          && lan.spec.infrastructure.annotations."lbipam.cilium.io/ips" == "192.168.1.195"
          && lib.elem "https-private-yourdomain-example-com" (names lan)
          && !(lib.elem "https-private-yourdomain-example-com" (names main))
          && lib.elem "https-open-yourdomain-example-com" (names main)
          && lib.elem "http" (names lan)
          && !(lib.hasInfix "Delete=false" (
            builtins.readFile "${labs.cilium-gateway.nixidyEnv.environmentPackage}/cilium-gateway/Gateway-nixlab-lan.yaml"
          ))
        )
        "Cilium's gateway: the lan Gateway has its own class, address (lanGatewayIp) and the lan hosts' listeners (and goes with its app, unlike the main one)"
      )
      (is (
        let
          cfg = object labs.cilium-gateway "cilium-gateway" "CiliumGatewayClassConfig" "nixlab-lan";
          cls = object labs.cilium-gateway "cilium-gateway" "GatewayClass" "cilium-lan";
        in
        cfg.spec.service.loadBalancerSourceRanges == [
          "192.168.1.0/24"
          "10.42.0.0/16"
          "10.0.100.0/24"
        ]
        && cfg.spec.service.loadBalancerSourceRangesPolicy == "Allow"
        && cls.spec.controllerName == "io.cilium/gateway-controller"
        && cls.spec.parametersRef.name == "nixlab-lan"
      ) "Cilium's gateway: the lan Gateway's Service takes only the LAN, the pod network and the VPN")
      (is (
        map (p: p.name)
          (object labs.cilium-gateway "cilium-gateway" "HTTPRoute" "https-redirect").spec.parentRefs == [
          "nixlab"
          "nixlab-lan"
        ]
      ) "Cilium's gateway: both Gateways redirect HTTP to HTTPS")
      (is (
        !(builtins.tryEval
          (mkTestLab (
            variants.cilium-gateway
            // {
              overrides = removeAttrs variants.cilium-gateway.overrides [ "lanGatewayIp" ];
            }
          )).nixidyEnv.environmentPackage.drvPath
        ).success
        &&
          lib.elem "lanGatewayIp (192.168.1.193) is also nginxIp: give the lan gateway an address of its own"
            (k8sVars { lanGatewayIp = "192.168.1.193"; }).errors
      ) "Cilium's gateway with lan routes needs lanGatewayIp, an address of its own")
      (is (
        !hasApp labs.default.nixidyEnv "ingress-nginx" && hasApp labs.default.nixidyEnv "traefik"
      ) "Traefik replaces ingress-nginx")
      (is (
        (gw labs.default).metadata.annotations."cert-manager.io/cluster-issuer" == "letsencrypt-prod"
      ) "cert-manager issues the listeners' certificates")
      (is (lib.elem "http" (listeners labs.default)) "an HTTP listener (redirecting to HTTPS)")
      (is (object labs.default "traefik" "HTTPRoute" "https-redirect" != null) "HTTP redirects to HTTPS")
      (is (lib.elem "https-status-yourdomain-example-com" (listeners labs.example-app)) "webApp: its host gets an HTTPS listener")
      (is (
        (lib.head example.parentRefs).sectionName == "https-status-yourdomain-example-com"
        && example.hostnames == [ "status.yourdomain.example.com" ]
      ) "webApp: its route attaches to that listener")
      (is (
        (lib.head (lib.head example.rules).backendRefs).name == "uptime-kuma"
      ) "webApp: the route reaches its Service")
      (is (
        lib.elem "tls-signal-yourdomain-example-com" (listeners labs.edge)
        && !(lib.elem "tls-signal-yourdomain-example-com" (listeners labs.default))
      ) "the Signal proxy gets a passthrough listener (only when it's on)")
      (is (
        (route labs.edge "signal-proxy" "TLSRoute" "signal-proxy").hostnames
        == [ "signal.yourdomain.example.com" ]
      ) "the Signal proxy's TLSRoute")
      (is (
        (lib.head (route labs.default "pihole" "HTTPRoute" "pihole").parentRefs).sectionName == "http"
      ) "Pi-hole's LAN names stay on plain HTTP")
      (is (lib.elem "https-grafana-yourdomain-example-com" (listeners labs.monitoring-full)) "Grafana (full monitoring) gets an HTTPS listener")
      (is (
        (lib.findFirst (e: e.name == "PGHOST") null
          (lib.head
            (object labs.backups-s3 "nextcloud-db-dump" "CronJob" "nextcloud-db-dump")
            .spec.jobTemplate.spec.template.spec.containers
          ).env
        ).value == "nextcloud-db"
      ) "the nightly dump reads the new database")
      (is (
        !(builtins.tryEval
          (mkTestLab {
            extraAppModules = [
              (
                { nixlab, ... }:
                nixlab.webApp {
                  name = "x";
                  image = "x";
                  port = 80;
                  ingressAnnotations = { };
                }
              )
            ];
          }).nixidyEnv.config.applications.x.objects
        ).success
      ) "ingressAnnotations is refused with a pointer to its replacement")
    ];

  # The Gateway health check, run by Lua as Argo CD would: accepted (even with
  # its certificates still missing) is Healthy, rejected is Degraded, not yet
  # seen by a controller is Progressing.
  gateway-health =
    let
      script =
        labs.default.nixidyEnv.config.applications.argocd.helm.releases.argocd.values.configs.cm."resource.customizations.health.gateway.networking.k8s.io_Gateway";
      test = pkgs.writeText "gateway-health.lua" ''
        local function check(obj)
          ${script}
        end
        local function expect(name, obj, want)
          local got = check(obj).status
          if got ~= want then error(name .. ": " .. got .. ", expected " .. want) end
          print("ok: " .. name .. " -> " .. got)
        end
        expect("accepted, listeners still without certificates", { status = { conditions = {
          { type = "Accepted", status = "True" }, { type = "Programmed", status = "False" } } } }, "Healthy")
        expect("rejected only for certificates not issued yet (as Traefik reports it)", { status = {
          conditions = { { type = "Accepted", status = "False", reason = "ListenersNotValid" } },
          listeners = {
            { name = "http", conditions = { { type = "ResolvedRefs", status = "True", reason = "ResolvedRefs" } } },
            { name = "https", conditions = { { type = "ResolvedRefs", status = "False", reason = "InvalidCertificateRef" },
                                             { type = "Programmed", status = "False", reason = "Invalid" } } } } } }, "Healthy")
        expect("rejected for another reason", { status = {
          conditions = { { type = "Accepted", status = "False", reason = "ListenersNotValid" } },
          listeners = { { name = "https", conditions = { { type = "ResolvedRefs", status = "False", reason = "InvalidRouteKinds" } } } } } }, "Degraded")
        expect("rejected outright", { status = { conditions = { { type = "Accepted", status = "False", reason = "Invalid", message = "bad" } } } }, "Degraded")
        expect("not seen yet", { status = {} }, "Progressing")
        expect("no status", {}, "Progressing")
      '';
    in
    pkgs.runCommand "test-gateway-health" {
      nativeBuildInputs = [ pkgs.lua ];
    } "lua ${test} && touch $out";

}
