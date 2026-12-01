# The edge: its proxy, the Telegram proxy, public DNS (Cloudflare) and the
# tunnel to a VPS.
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
  secretsScript,
  variants,
}:

let
  # The DDNS CronJob's container, and its script.
  ddns =
    lab:
    lib.head
      (object lab "cloudflare-ddns" "CronJob" "cloudflare-ddns")
      .spec.jobTemplate.spec.template.spec.containers;
  ddnsScript = lab: lib.concatStrings (ddns lab).args;
in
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

  # The edge proxy (HAProxy, in front of the gateway) and the proxies behind it.
  edge =
    let
      cfg = (object labs.edge "haproxy" "ConfigMap" "haproxy-config").data."haproxy.cfg";
      gatewayService = lab: object lab "traefik" "Service" "traefik";
      gatewayArgs =
        lib.concatStringsSep " "
          (lib.head (object labs.edge "traefik" "Deployment" "traefik").spec.template.spec.containers).args;
      servicePorts = map (p: p.port) (object labs.edge "haproxy" "Service" "haproxy").spec.ports;
      proxyPod = app: (object labs.edge app "Deployment" app).spec.template.spec;
    in
    expect "edge" [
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
            l = mkTestLab (
              lib.recursiveUpdate variants.edge {
                overrides.apps.nextcloud = {
                  enable = true;
                  nixosImage = true;
                };
              }
            );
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
    ];

  # Public DNS on Cloudflare: ExternalDNS, DDNS records, and Cloudflare off.
  cloudflare = expect "cloudflare" [
    (is (hasApp labs.default.nixidyEnv "externaldns-cloudflare") "Cloudflare on: ExternalDNS for Cloudflare deployed")
    (is (
      !hasApp labs.no-cloudflare.nixidyEnv "externaldns-cloudflare"
    ) "Cloudflare off: no ExternalDNS for Cloudflare")
    (is (!hasApp labs.no-cloudflare.nixidyEnv "cloudflare-ddns") "Cloudflare off: no DDNS")
    (is (!hasApp labs.no-cloudflare.nixidyEnv "signal-proxy") "Cloudflare off: no Signal proxy")
    (is (
      !lib.hasInfix "cloudflare-api-token" (secretsScript labs.no-cloudflare)
    ) "Cloudflare off: the token isn't pushed")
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
  ];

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
