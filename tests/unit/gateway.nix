# The gateway (Traefik, Gateway API): routes, certificates, its health check,
# and the Caddy configurations.
{
  expect,
  hasApp,
  is,
  labs,
  lib,
  mkTestLab,
  object,
  pkgs,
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
          # single sign-on's (and the catalog's Nextcloud, a vpn app)
          labs.sso
          # vpn apps' sites alone
          labs.exposure
        ]
    }; do
      # ... and a restart (certificate renewal) waits 10s at most for open
      # requests (Caddy's default: forever).
      caddy adapt --config "$f" --adapter caddyfile | grep -c '"grace_period":10000000000' >/dev/null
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
    in
    expect "gateway" [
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
