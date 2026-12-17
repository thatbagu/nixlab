# The internal CA's certificate to download (certManager.caPage), when the
# lab has one (cert-manager without Cloudflare: cert-manager.nix):
# https://ca.<domain>, a short page on trusting it on your devices and the
# certificate itself, /nixlab-ca.crt. `nixlab ca` fetches it too
# (tools/secrets/ca.nix).
#
# Only the public certificate, never a key: it comes from a certificate of
# the same issuer, whose Secret has the CA's certificate as ca.crt; the pod
# mounts that one key alone (the CA's own Secret, homelab-ca, with its
# private key, stays in cert-manager's namespace, unread). Caddy serves the
# two files and nothing else (no admin endpoint, nothing written).
# Its level and host: modules/vars/derived.nix webUis.ca.
{
  lib,
  vars,
  nixlab,
  ...
}:

let
  ui = vars.webUis.ca;
  name = "ca";
  file = "nixlab-ca.crt";
  certSecret = "ca-page-certificate";

  caddyfile = ''
    {
      admin off
      auto_https off
      persist_config off
    }
    :8080 {
      header X-Content-Type-Options nosniff
      handle /${file} {
        root * /cert
        header Content-Type application/x-x509-ca-cert
        header Content-Disposition "attachment; filename=\"${file}\""
        file_server
      }
      handle / {
        root * /page
        file_server
      }
      handle {
        respond "Not found" 404
      }
    }
  '';

  page = ''
    <!doctype html>
    <html lang="en">
    <head>
    <meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1">
    <title>${vars.domain}: trust the lab's certificates</title>
    <style>
    body{font-family:system-ui,sans-serif;max-width:42rem;margin:2rem auto;padding:0 1rem;line-height:1.5;color:#1b1b1b;background:#fff}
    a.button{display:inline-block;padding:.6rem 1.2rem;background:#2d5fb3;color:#fff;border-radius:.4rem;text-decoration:none}
    code{background:#f0f0f0;padding:0 .2rem;border-radius:.2rem}
    @media (prefers-color-scheme: dark){body{color:#e6e6e6;background:#161616}code{background:#2a2a2a}}
    </style>
    </head>
    <body>
    <h1>Trust ${vars.domain}'s certificates</h1>
    <p>The lab's HTTPS certificates come from its own certificate authority (CA). Trust it once on each device and every https://&hellip;.${vars.domain} page opens without a warning.</p>
    <p><a class="button" href="/${file}" download>Download the CA certificate</a></p>
    <p>It's the public certificate only: it lets your device check the lab's certificates, nothing more. To be sure it's yours, compare its SHA-256 fingerprint with what <code>nixlab ca</code> prints on your computer.</p>
    <h2>Install it</h2>
    <ul>
    <li><b>macOS</b>: open the file, add it to the System keychain; in Keychain Access, open it, Trust, &ldquo;Always Trust&rdquo;.</li>
    <li><b>Windows</b>: open the file, Install Certificate, Local Machine, &ldquo;Trusted Root Certification Authorities&rdquo;.</li>
    <li><b>iPhone, iPad</b>: open the file, then Settings, Profile Downloaded, Install; then Settings, General, About, Certificate Trust Settings, turn it on.</li>
    <li><b>Android</b>: Settings, Security, Encryption &amp; credentials, Install a certificate, CA certificate.</li>
    <li><b>NixOS</b>: <code>security.pki.certificateFiles = [ ./${file} ];</code></li>
    <li><b>Debian, Ubuntu</b>: <code>sudo cp ${file} /usr/local/share/ca-certificates/ &amp;&amp; sudo update-ca-certificates</code></li>
    <li><b>Fedora, Arch</b>: <code>sudo trust anchor ${file}</code></li>
    <li><b>Firefox</b> (its own list): Settings, Privacy &amp; Security, Certificates, View Certificates, Authorities, Import, &ldquo;Trust this CA to identify websites&rdquo;.</li>
    </ul>
    <p>Until then your browser warns about this page too: that's expected, once.</p>
    </body>
    </html>
  '';
  ownPage =
    w:
    w
    // {
      nixlab = removeAttrs w.nixlab [
        "routes"
        "healthchecks"
      ];
    };
in
{
  config = lib.mkMerge [
    {
      docs.services.ca-page.summary = "Downloads the internal CA's certificate, at `https://ca.<domain>`, when it's in use.";
    }
    (lib.mkIf ui.enable (
      lib.mkMerge [
        # One of nixlab's own pages (the gateway's routes say so), when the
        # gateway or the VPN serves it.
        (lib.mkIf (vars.layers.ingress || ui.exposure == "vpn") {
          nixlab.gateway.exposures."${name}/${name}".platform = true;
        })
        # nixlab's own page, like Grafana's and Pi-hole's: no monitor of its
        # own on the status page (nixlab.routes, nixlab.healthchecks are your
        # apps').
        (ownPage (
          nixlab.webApp {
            inherit name;
            inherit (ui) host exposure;
            image = nixlab.images.caddy;
            port = 8080;
            command = [
              "caddy"
              "run"
              "--config"
              "/etc/caddy/Caddyfile"
              "--adapter"
              "caddyfile"
            ];
            # As the VPN pod's Caddy (the same image) runs: the image's caddy
            # carries a file capability (to bind :80), which a non-root user
            # without privilege escalation can't exec. It writes only its
            # scratch (XDG paths in /tmp) and serves two read-only mounts.
            env = {
              XDG_CONFIG_HOME = "/tmp";
              XDG_DATA_HOME = "/tmp";
            };
            resources = {
              requests = {
                cpu = "5m";
                memory = "16Mi";
              };
              limits.memory = "64Mi";
            };
            extraResources = [
              {
                apiVersion = "v1";
                kind = "ConfigMap";
                metadata = {
                  name = "ca-page";
                  namespace = name;
                };
                data = {
                  Caddyfile = caddyfile;
                  "index.html" = page;
                };
              }
              # A certificate of the internal CA, for its ca.crt: the CA's own.
              {
                apiVersion = "cert-manager.io/v1";
                kind = "Certificate";
                metadata = {
                  name = certSecret;
                  namespace = name;
                };
                spec = {
                  secretName = certSecret;
                  dnsNames = [ ui.host ];
                  issuerRef = {
                    name = vars.tls.defaultIssuer;
                    kind = "ClusterIssuer";
                  };
                };
              }
            ];
            extraVolumes = [
              {
                name = "caddyfile";
                configMap = {
                  name = "ca-page";
                  items = [
                    {
                      key = "Caddyfile";
                      path = "Caddyfile";
                    }
                  ];
                };
              }
              {
                name = "page";
                configMap = {
                  name = "ca-page";
                  items = [
                    {
                      key = "index.html";
                      path = "index.html";
                    }
                  ];
                };
              }
              # The CA's certificate alone: ca.crt, not the Secret's tls.key.
              {
                name = "certificate";
                secret = {
                  secretName = certSecret;
                  items = [
                    {
                      key = "ca.crt";
                      path = file;
                    }
                  ];
                };
              }
            ];
            extraMounts = [
              {
                name = "caddyfile";
                mountPath = "/etc/caddy";
                readOnly = true;
              }
              {
                name = "page";
                mountPath = "/page";
                readOnly = true;
              }
              {
                name = "certificate";
                mountPath = "/cert";
                readOnly = true;
              }
            ];
          }
        ))
      ]
    ))
  ];
}
