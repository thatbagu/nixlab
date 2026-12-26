# A Telegram (MTProto) proxy with fake TLS (apps.telegram-proxy): to a
# censor it looks like HTTPS to www.google.com. It shares port 443 with the
# gateway behind the edge proxy, which sends it every TLS connection that
# isn't for one of your domains. Clients connect to telegram.<domain>:443 with the
# secret "ee" + telegram_proxy_secret + hex("www.google.com").
# A catalog app that runs only on Kubernetes: the platform routes it (the
# edge proxy, the gateway's TLS passthrough), which has no native
# counterpart. Its module is the nixidy module below.
{ images }:
{
  meta = {
    category = "Privacy";
    title = "Telegram Proxy";
    icon = "telegram";
    description = "A Telegram proxy on port 443, disguised as HTTPS, for people where Telegram is blocked.";
    homepage = "https://github.com/9seconds/mtg";
    health = null; # not HTTP: the edge proxy's fallback for TLS
    # Public by nature: a proxy for people elsewhere, reached through the
    # edge proxy (not an app route, so apps.<name>.exposure doesn't apply).
    exposure = "public";
    runtimes = [ "kubernetes" ];
    # One recommended form (Kubernetes only, the platform's module above):
    # no switching to check (docs/catalog-entries.md, "Catalog tiers").
    tier = "standard";
  };
  # No volumes, so nothing to recognize or import (its import section:
  # lib/catalog/import.nix derives an empty one for any entry without
  # data, no `import` of its own needed here).
  module =
    { lib, vars, ... }:

    let
      namespace = vars.namespaces.telegramProxy;

      deploymentResource = {
        apiVersion = "apps/v1";
        kind = "Deployment";
        metadata = {
          name = "telegram-proxy";
          inherit namespace;
        };
        spec = {
          replicas = 1;
          selector.matchLabels.app = "telegram-proxy";
          template = {
            metadata.labels.app = "telegram-proxy";
            spec = {
              automountServiceAccountToken = false;
              containers = [
                {
                  name = "telegram-proxy";
                  # mtg: no startup handshake probe, so it works behind k8s NAT.
                  image = images.mtg;
                  # A scratch image (no shell): Kubernetes expands $(MTP_SECRET).
                  # simple-run takes a fake-TLS secret: ee + secret + hex(server name).
                  securityContext.allowPrivilegeEscalation = false;
                  command = [ "/mtg" ];
                  args = [
                    "simple-run"
                    "0.0.0.0:443"
                    "ee$(MTP_SECRET)7777772e676f6f676c652e636f6d"
                  ];
                  ports = [
                    {
                      name = "mtproto";
                      containerPort = 443;
                      protocol = "TCP";
                    }
                  ];
                  env = [
                    {
                      name = "MTP_SECRET";
                      valueFrom.secretKeyRef = {
                        name = "telegram-proxy-secrets";
                        key = "secret";
                      };
                    }
                  ];
                  resources = {
                    requests = {
                      cpu = "10m";
                      memory = "16Mi";
                    };
                    limits = {
                      cpu = "200m";
                      memory = "64Mi";
                    };
                  };
                }
              ];
            };
          };
        };
      };

      serviceResource = {
        apiVersion = "v1";
        kind = "Service";
        metadata = {
          name = "telegram-proxy";
          inherit namespace;
        };
        spec = {
          type = "ClusterIP";
          selector.app = "telegram-proxy";
          ports = [
            {
              name = "mtproto";
              port = 443;
              targetPort = 443;
              protocol = "TCP";
            }
          ];
        };
      };
    in
    {
      applications.telegram-proxy = lib.mkIf vars.features.telegramProxy {
        inherit namespace;
        syncWave = 4;
        yamls = map builtins.toJSON [
          deploymentResource
          serviceResource
        ];
      };
    };
}
