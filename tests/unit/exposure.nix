# exposure = "vpn": apps only VPN users reach, served by the VPN's own Caddy
# (on Kubernetes: the WireGuard pod's; natively: the gateway's, only to the
# VPN), never through the gateway or in public DNS.
{
  expect,
  is,
  k8sVars,
  labs,
  lib,
  master,
  mkTestLab,
  object,
  pkgs,
  refused,
  renders,
  variants,
}:

let
  host = name: "${name}.yourdomain.example.com";
  caddyfile = lab: (object lab "wireguard" "ConfigMap" "wireguard-config").data.Caddyfile;
  # A vpn app's site block in the VPN's Caddyfile (up to the next site).
  site =
    lab: name:
    lib.head (
      lib.splitString "\n\n\n" (lib.elemAt (lib.splitString "${host name}:443 {" (caddyfile lab)) 1)
    );
  vpnApp =
    extra:
    { nixlab, ... }:
    nixlab.webApp (
      {
        name = "vault";
        image = "docker.io/traefik/whoami:v1.11.0";
        port = 80;
        exposure = "vpn";
      }
      // extra
    );
  # Single sign-on (the other Caddyfile), and the VPN's Caddy for vpn apps
  # alone (no single sign-on).
  ssoVpn = mkTestLab (variants.sso // { extraAppModules = [ (vpnApp { }) ]; });
  appsOnly = mkTestLab { extraAppModules = [ (vpnApp { }) ]; };
  edgeVpn = mkTestLab (variants.edge // { extraAppModules = [ (vpnApp { }) ]; });
  deployment = lab: (object lab "wireguard" "Deployment" "wireguard").spec.template.spec;
  caddy = lab: lib.findFirst (c: c.name == "caddy") null (deployment lab).containers;
  certsVolume = lab: lib.findFirst (v: v.name == "certs") null (deployment lab).volumes;
  piholeDns = lab: lab.nixidyEnv.config.applications.pihole.helm.releases.pihole.values.dnsmasq;
  externalDnsArgs =
    lab: app: lab.nixidyEnv.config.applications.${app}.helm.releases.${app}.values.extraArgs;
  ddnsScript =
    lab:
    lib.concatStrings
      (lib.head
        (object lab "cloudflare-ddns" "CronJob" "cloudflare-ddns")
        .spec.jobTemplate.spec.template.spec.containers
      ).args;

  # Natively (no Kubernetes): the catalog lab, Vaultwarden VPN-only by default.
  native = master labs.catalog;
  vhost = h: native.services.caddy.virtualHosts.${h}.extraConfig;
  nativeVpn =
    overrides: extra:
    master (
      mkTestLab (
        lib.recursiveUpdate variants.catalog { inherit overrides; }
        // {
          extraAppModules = [
            (
              { nixlab, ... }:
              nixlab.app (
                {
                  name = "vault";
                  port = 8090;
                  image = "docker.io/traefik/whoami:v1.11.0";
                  runtime = "native";
                  node = "tmaster";
                  exposure = "vpn";
                }
                // extra
              )
            )
          ];
        }
      )
    );
  nativeRefused =
    overrides: extra:
    !(builtins.tryEval (nativeVpn overrides extra).system.build.toplevel.drvPath).success;
in
{
  # The VPN's Caddyfiles with vpn apps parse (Caddy's own adapter), and so
  # do the native gateway's vpn and lan sites.
  exposure-vpn-caddyfiles =
    pkgs.runCommand "exposure-vpn-caddyfiles" { nativeBuildInputs = [ pkgs.caddy ]; }
      ''
        export HOME=$TMPDIR
        for f in ${
          lib.concatMapStringsSep " " (lab: builtins.toFile "Caddyfile" (caddyfile lab)) [
            labs.exposure
            ssoVpn
            appsOnly
          ]
        } ${
          lib.concatMapStringsSep " " (h: pkgs.writeText "Caddyfile" "${h} {\n${vhost h}\n}\n") [
            "vaultwarden.home.arpa"
            "jellyfin.home.arpa"
          ]
        }; do
          caddy adapt --config "$f" --adapter caddyfile >/dev/null
        done
        touch $out
      '';

  exposure-vpn = expect "exposure-vpn" [
    # Kubernetes: no route, served by the VPN's Caddy.
    (is (
      object labs.exposure "vault" "HTTPRoute" "vault" == null
      && object labs.exposure "vault" "Middleware" "nixlab-lan-vault" == null
      && object labs.exposure "natvpn" "HTTPRoute" "natvpn" == null
      && !(lib.elem (host "vault") labs.exposure.nixidyEnv.config.nixlab.gateway.hosts)
      && !(lib.any (l: l.hostname or null == host "vault")
        (object labs.exposure "traefik" "Gateway" "nixlab").spec.listeners
      )
      && !(lib.any (l: l.hostname or null == host "vault")
        (object labs.cilium-gateway "cilium-gateway" "Gateway" "nixlab-lan").spec.listeners
      )
    ) "no gateway route, middleware or listener (Traefik's or Cilium's)")
    (is (
      object labs.exposure "vault" "Deployment" "vault" != null
      && object labs.exposure "vault" "Service" "vault" != null
      && object labs.exposure "natvpn" "EndpointSlice" "natvpn-native" != null
    ) "the app and its Service stay (other apps may call it)")
    (is
      (
        lib.hasInfix "reverse_proxy http://vault.vault.svc.cluster.local:80 {" (site labs.exposure "vault")
        && lib.hasInfix "@vpn_users remote_ip 10.0.100.0/24\n" (site labs.exposure "vault")
        && lib.hasInfix "tls /certs/vpn-vault-yourdomain-example-com/tls.crt /certs/vpn-vault-yourdomain-example-com/tls.key" (
          site labs.exposure "vault"
        )
        && lib.hasInfix "respond \"Not for this VPN user\" 403" (site labs.exposure "vault")
      )
      "the VPN's Caddy serves its host with its own certificate, to every VPN user, proxying to its Service"
    )
    (is (lib.hasInfix "reverse_proxy http://natvpn.natvpn.svc.cluster.local:80 {" (site labs.exposure "natvpn")) "a native app (with k3s): through its Service and EndpointSlice, as the gateway would")
    (is (lib.hasInfix "reverse_proxy http://vault.vault.svc.cluster.local:80 {" (site labs.cilium-gateway "vault")) "the same with Cilium's gateway (vpn apps don't touch the gateway)")
    (is (
      lib.hasInfix "@vpn_users remote_ip 10.0.100.3\n" (site labs.exposure "fam")
      && !(lib.hasInfix "10.0.100.2" (site labs.exposure "fam"))
    ) "vpnGroups = [ \"family\" ]: only the family's users' addresses (bob), everyone else 403")
    (is (
      let
        c = object labs.exposure "wireguard" "Certificate" "vpn-vault-yourdomain-example-com";
      in
      c.spec.dnsNames == [ (host "vault") ]
      && c.spec.secretName == "vpn-vault-yourdomain-example-com"
      && c.metadata.namespace == "wireguard-system"
      && (object ssoVpn "wireguard" "Certificate" "sso-tls") != null
    ) "a cert-manager Certificate per vpn host, in the VPN's namespace (next to single sign-on's)")
    (is (
      lib.elem "vpn-vault-yourdomain-example-com" (
        map (s: s.secret.name) (certsVolume ssoVpn).projected.sources
      )
      && lib.elem "sso-tls" (map (s: s.secret.name) (certsVolume ssoVpn).projected.sources)
      && lib.elem {
        name = "certs";
        mountPath = "/certs";
        readOnly = true;
      } (caddy labs.exposure).volumeMounts
      && lib.hasInfix "cat /certs/*/tls.crt | sha256sum" (
        lib.concatStringsSep " " (caddy labs.exposure).command
      )
    ) "every certificate mounted in Caddy at /certs/<name>/, and a renewal of any restarts it")
    (is (
      lib.hasInfix "tls /certs/sso-tls/tls.crt" (caddyfile ssoVpn)
      && lib.hasInfix "X-Remote-User \"alice\"" (caddyfile ssoVpn)
      && lib.hasInfix "${host "vault"}:443 {" (caddyfile ssoVpn)
    ) "single sign-on's VPN path keeps working next to vpn apps")
    (is (
      (caddy appsOnly) != null
      && !(lib.hasInfix "sso-tls" (caddyfile appsOnly))
      && object appsOnly "wireguard" "Certificate" "sso-tls" == null
      && lib.hasInfix "${host "vault"}:443 {" (caddyfile appsOnly)
      && !(lib.hasInfix "X-Remote-User" (caddyfile appsOnly))
    ) "without single sign-on, the VPN's Caddy runs for vpn apps alone")
    # DNS: Pi-hole points at the VPN, nothing public.
    (is (lib.elem "address=/${host "vault"}/10.0.100.1" (piholeDns labs.exposure).customDnsEntries) "Pi-hole resolves a vpn host to the VPN server address")
    (is (
      lib.elem "--exclude-domains=${host "vault"}" (externalDnsArgs labs.exposure "externaldns-pihole")
      && lib.elem "--exclude-domains=${host "vault"}" (
        externalDnsArgs labs.exposure "externaldns-cloudflare"
      )
    ) "ExternalDNS (Pi-hole's and Cloudflare's) leaves vpn hosts alone")
    (is (
      !(lib.hasInfix "vault.yourdomain" (ddnsScript labs.exposure))
      && !(lib.hasInfix "fam.yourdomain" (ddnsScript labs.exposure))
    ) "no public DNS record (DDNS)")
    (is (lib.hasInfix "tcp-request content reject if { req.ssl_sni -i ${host "vault"} }"
      (object edgeVpn "haproxy" "ConfigMap" "haproxy-config").data."haproxy.cfg"
    ) "the edge proxy refuses a vpn host by its server name")
    (
      let
        monitored =
          (import ../../modules/core/status { inherit lib; }).implementations.kubernetes.monitored
            {
              nixidy = labs.exposure.nixidyEnv.config;
            };
        byApp = lib.listToAttrs (map (m: lib.nameValuePair m.app m) monitored);
      in
      is (
        byApp.vault == {
          app = "vault";
          host = host "vault";
          group = "vault";
          target = "vault.vault.svc:80";
        }
        && byApp ? natvpn
      ) "the status page checks it at its Service (it has no route through the gateway)"
    )
    # Errors.
  ];

  # exposure = "vpn" refused where it can't work: without the VPN or
  # cert-manager, unknown or empty vpnGroups, with the gateway's login.
  exposure-vpn-refused = expect "exposure-vpn-refused" [
    (is (
      let
        v = k8sVars { vpn.enable = false; };
      in
      v.exposure.errors "vault" "vpn" == [
        "vault: exposure = \"vpn\" serves it only through the VPN, which is off: turn the VPN on (vpn.enable = true), or use \"lan\""
      ]
      && (k8sVars { }).exposure.errors "vault" "vpn" == [ ]
      && (k8sVars { }).exposure.errors "vault" "lan" == [ ]
    ) "\"vpn\" without the VPN is an error naming the app")
    (is (refused {
      overrides.vpn.enable = false;
      extraAppModules = [ (vpnApp { }) ];
    }) "... and the render refuses it")
    (is (refused {
      overrides.certManager.enable = false;
      extraAppModules = [ (vpnApp { }) ];
    }) "... and without cert-manager (its certificate)")
    (is (
      (k8sVars { }).exposure.vpnGroupErrors "vault" "vpn" [ "family" ] == [ ]
      &&
        (k8sVars { vpn.groups.kids.allowedNetworks = [ ]; }).exposure.vpnGroupErrors "vault" "vpn" [
          "kids"
        ] == [ ]
      &&
        (k8sVars { }).exposure.vpnGroupErrors "vault" "vpn" [ "famly" ] == [
          "vault: vpnGroups: \"famly\" isn't a VPN group: admin, family, friends, guests (vpn.groups adds more)"
        ]
    ) "vpnGroups: an unknown group is named (vpn.groups' own are known)")
    (is (refused { extraAppModules = [ (vpnApp { vpnGroups = [ "famly" ]; }) ]; }) "... and refused")
    (is (refused {
      extraAppModules = [
        (vpnApp {
          exposure = "lan";
          vpnGroups = [ "family" ];
        })
      ];
    }) "vpnGroups without exposure = \"vpn\" is refused")
    (is (refused {
      extraAppModules = [ (vpnApp { vpnGroups = [ ]; }) ];
    }) "vpnGroups = [ ] (nobody) is refused")
    (is (refused {
      extraAppModules = [ (vpnApp { auth = true; }) ];
    }) "auth = true with \"vpn\" is refused (the login is the gateway's)")
    (is (refused {
      overrides = {
        statusPage = {
          enable = true;
          exposure = "vpn";
        };
        vpn.enable = false;
      };
    }) "statusPage.exposure = \"vpn\" without the VPN is refused")

    # Without Kubernetes: the gateway's Caddy, only to the VPN.
  ];

  # exposure = "vpn" without Kubernetes: the master's Caddy, only to the
  # VPN, and its firewall.
  exposure-vpn-native = expect "exposure-vpn-native" [
    (is
      (
        lib.hasInfix "@outside not remote_ip 10.0.100.0/24\nrespond @outside 403" (
          vhost "vaultwarden.home.arpa"
        )
        && !(lib.hasInfix "192.168.1.0/24" (vhost "vaultwarden.home.arpa"))
        && !(lib.hasInfix "127.0.0.1/8" (vhost "vaultwarden.home.arpa"))
      )
      "natively: Caddy answers a vpn app only to the VPN (not the LAN, nor the machine: the tunnel comes from there)"
    )
    (is (lib.hasInfix "@outside not remote_ip 10.0.100.3\n"
      (nativeVpn { } { vpnGroups = [ "family" ]; })
      .services.caddy.virtualHosts."vault.home.arpa".extraConfig
    ) "natively: vpnGroups lets in only those groups' users")
    (is (lib.hasInfix "-i wg0 -d 10.0.100.1 -p tcp -m multiport --dports 80,443 -j nixos-fw-accept" native.networking.firewall.extraCommands) "natively: every VPN peer may reach the gateway at the VPN address (Caddy decides)")
    (is (
      lib.hasInfix "vars {http.request.local.host} 10.0.100.1\n  not remote_ip 10.0.100.2" (
        vhost "jellyfin.home.arpa"
      )
      && lib.hasInfix "respond @vpn_door 403" (vhost "jellyfin.home.arpa")
    ) "natively: lan apps refuse other peers than admins at the VPN address (opened for vpn apps)")
    (is (
      lib.elem "10.0.100.1 vault.home.arpa"
        (nativeVpn { pihole.enable = true; } { }).services.pihole-ftl.settings.dns.hosts
      &&
        lib.elem "192.168.1.10 jellyfin.home.arpa"
          (nativeVpn { pihole.enable = true; } { }).services.pihole-ftl.settings.dns.hosts
    ) "natively: Pi-hole resolves a vpn app to the VPN address, the others to the gateway")
    (is (
      let
        noVpn = {
          vpn.enable = false;
          apps.vaultwarden.exposure = "lan";
        };
      in
      !(nativeRefused noVpn { exposure = "lan"; }) && nativeRefused noVpn { }
    ) "natively: \"vpn\" needs the native VPN")
  ];

  # exposure = "lan" or "public" on the gateway: Traefik's allow-lists, or Cilium's
  # lan Gateway at an address of its own; and what refuses lan apps.
  exposure-lan =
    let
      gw = lab: object lab "traefik" "Gateway" "nixlab";
      listeners = lab: map (l: l.name) (gw lab).spec.listeners;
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
    expect "exposure-lan" [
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
      (is (refused
        (
          variants.exposure
          // {
            overrides = variants.exposure.overrides // {
              metallb.enable = false;
            };
          }
        )
      ) "exposure = \"lan\" is refused with servicelb on several nodes (it hides the clients' addresses)")
      (is (
        refused (
          variants.exposure
          // {
            overrides = variants.exposure.overrides // {
              tunnel = {
                enable = true;
                server = "vps.example.com:2333";
              };
            };
          }
        )
        && renders (mkTestLab {
          overrides.tunnel = {
            enable = true;
            server = "vps.example.com:2333";
          };
        })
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
        refused (
          variants.cilium-gateway
          // {
            overrides = removeAttrs variants.cilium-gateway.overrides [ "lanGatewayIp" ];
          }
        )
        &&
          lib.elem "lanGatewayIp (192.168.1.193) is also nginxIp: give the lan gateway an address of its own"
            (k8sVars { lanGatewayIp = "192.168.1.193"; }).errors
      ) "Cilium's gateway with lan routes needs lanGatewayIp, an address of its own")
    ];
}
