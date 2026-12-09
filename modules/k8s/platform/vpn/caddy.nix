# The VPN pod's Caddy: the VPN-only HTTPS entrance at the VPN server's
# address, for apps with exposure = "vpn" and single sign-on (sso.nix). The
# sites (hosts, upstreams, who each lets in) are the VPN's (core/vpn/);
# here, its Caddyfile, its certificates, the watcher that reloads it on a
# renewal and the filter that leaves out a site whose certificate isn't
# there yet.
{
  lib,
  vars,
  vpn,
  sso,
}:

let
  inherit (import ../../../../lib/images.nix { inherit lib; }) images;
  inherit (lib) concatStringsSep;

  # --- apps with exposure = "vpn" ----------------------------------------------
  # No gateway route: Caddy here serves each one's host on the VPN server
  # address, with its own certificate (picked by the TLS server name),
  # proxying to the app's Service. Every VPN peer reaches this Caddy (it's
  # INPUT, which the per-peer chain doesn't filter), so its remote_ip matcher
  # is what lets in only VPN users (or, with vpnGroups, those groups' users).
  vpnApps = vpn.sites;
  tlsOf = secret: "tls /certs/${secret}/tls.crt /certs/${secret}/tls.key";
  vpnSites = concatStringsSep "\n" (
    map (a: ''

      ${a.host}:443 {
        ${tlsOf (vars.exposure.certName a.host)}
      ${lib.optionalString (a.sources != [ ]) ''
        @vpn_users remote_ip ${concatStringsSep " " a.sources}
        handle @vpn_users {
          reverse_proxy ${a.upstream} {
            header_up X-Real-IP {remote_host}
          }
        }
      ''}
        handle {
          respond "Not for this VPN user" 403
        }
      }
    '') vpnApps
  );
  # Caddy's admin API, for the watcher's reload only: a socket in the
  # container's own /tmp, which no other container or VPN peer reaches.
  adminSocket = "unix//tmp/caddy-admin.sock";
  # Caddy's global options.
  caddyGlobal = ''
    {
      admin ${adminSocket}
      auto_https off
      # A reload (certificate renewal) waits at most this long for open
      # requests (one long download) on the old config, not forever.
      grace_period 10s
    }
  '';
  # Only vpn apps (no single sign-on): their sites alone.
  generateCaddyfileApps = ''
    ${caddyGlobal}
    ${vpnSites}
  '';

  # The Caddy container's command (see it there).
  caddyWrapper = ''
    render() { awk -v certs=/certs ${lib.escapeShellArg caddySites} /etc/caddy/Caddyfile > /tmp/Caddyfile; }
    run() { render; caddy run --config /tmp/Caddyfile --adapter caddyfile & pid=$!; }
    certs() { cat /certs/*/tls.crt | sha256sum; } 2>/dev/null
    trap 'kill -TERM $pid 2>/dev/null; wait $pid; exit 0' TERM INT
    seen=$(certs); run
    while :; do
      sleep 60 & wait $!
      kill -0 $pid 2>/dev/null || exit 1
      now=$(certs)
      [ "$now" = "$seen" ] && continue
      echo "certificate renewed: reloading Caddy"
      seen=$now; render
      caddy reload --config /tmp/Caddyfile --adapter caddyfile --address ${adminSocket} --force && continue
      echo "reload failed: restarting Caddy"
      kill -TERM $pid; wait $pid; run
    done
  '';
  # The Caddyfile without the sites whose certificate (tls /certs/<Secret>/)
  # isn't there yet: each top-level block, kept if every file it names is.
  caddySites = ''
    function there(f, l) { if ((getline l < f) > 0) { close(f); return 1 } return 0 }
    function keep(b, s) {
      while (match(b, "tls /certs/[^/]+/")) {
        s = substr(b, RSTART + 11, RLENGTH - 12)
        if (!there(certs "/" s "/tls.crt") || !there(certs "/" s "/tls.key")) {
          print "no certificate " s " yet: its site waits" > "/dev/stderr"
          return 0
        }
        b = substr(b, RSTART + RLENGTH)
      }
      return 1
    }
    {
      block = block $0 "\n"
      depth += gsub(/[{]/, "{") - gsub(/[}]/, "}")
      if (depth == 0) { if (keep(block)) printf "%s", block; block = "" }
    }
    END { printf "%s", block }
  '';

  # Its certificates, each a Secret mounted at /certs/<name>/: single
  # sign-on's (sso-tls), and one per vpn app's host.
  certSecrets =
    lib.optional vpn.sso.enable "sso-tls" ++ map (a: vars.exposure.certName a.host) vpnApps;

  # A certificate for Caddy, in this namespace (it can't mount another's):
  # single sign-on's, and each vpn app's (the gateway doesn't serve them).
  cert = name: host: {
    apiVersion = "cert-manager.io/v1";
    kind = "Certificate";
    metadata = {
      inherit name;
      namespace = vars.namespaces.wireguard;
    };
    spec = {
      secretName = name;
      issuerRef = {
        name = vars.tls.defaultIssuer;
        kind = "ClusterIssuer";
      };
      dnsNames = [ host ];
    };
  };
in
{
  # The Caddy proxy runs for single sign-on, or vpn apps.
  enable = vpn.sso.enable || vpnApps != [ ];

  caddyfile =
    if vpn.sso.enable then
      sso.caddyfile { inherit caddyGlobal tlsOf vpnSites; }
    else
      generateCaddyfileApps;

  certificates =
    lib.optional vpn.sso.enable (cert "sso-tls" vpn.sso.host)
    ++ map (a: cert (vars.exposure.certName a.host) a.host) vpnApps;

  container = {
    # The VPN-only HTTPS entrance (single sign-on, vpn apps), which
    # knows each VPN user by address.
    name = "caddy";
    image = images.caddy;
    # Caddy reads its certificates when it loads its config: when
    # cert-manager renews one, the watcher reloads it gracefully
    # (through the admin socket, --force: the config's text is the
    # same), or it would serve the old one until it expired; a failed
    # reload falls back to a restart. It serves only the sites whose
    # certificate is there (cert-manager may not have issued one yet:
    # Caddy refuses a config with a missing file), and reloads when
    # one appears.
    command = [
      "sh"
      "-c"
      caddyWrapper
    ];
    ports = [
      {
        name = "https";
        containerPort = 443;
        protocol = "TCP";
      }
    ];
    resources = {
      requests = {
        cpu = "50m";
        memory = "64Mi";
      };
      limits = {
        cpu = "200m";
        memory = "128Mi";
      };
    };
    volumeMounts = [
      {
        name = "caddy-config";
        mountPath = "/etc/caddy";
      }
      {
        name = "certs";
        mountPath = "/certs";
        readOnly = true;
      }
      {
        name = "caddy-data";
        mountPath = "/data";
      }
    ];
  };

  volumes = [
    {
      name = "caddy-config";
      configMap = {
        name = "wireguard-config";
        items = [
          {
            key = "Caddyfile";
            path = "Caddyfile";
          }
        ];
      };
    }
    {
      # Every certificate, at /certs/<Secret>/tls.{crt,key}.
      name = "certs";
      # Optional: until cert-manager has issued one (Let's Encrypt
      # down, a rate limit), the pod still starts, with WireGuard;
      # Caddy serves the sites whose certificate is there.
      projected.sources = map (secret: {
        secret = {
          name = secret;
          optional = true;
          items =
            map
              (key: {
                inherit key;
                path = "${secret}/${key}";
              })
              [
                "tls.crt"
                "tls.key"
              ];
        };
      }) certSecrets;
    }
    {
      name = "caddy-data";
      emptyDir = { };
    }
  ];
}
