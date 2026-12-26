# A catalog app that runs only on Kubernetes: the platform routes it (the
# edge proxy, the gateway's TLS passthrough), which has no native
# counterpart. Its module is the nixidy module below.
{ images }:
{
  meta = {
    category = "Privacy";
    title = "Signal Proxy";
    icon = "signal";
    description = "A Signal TLS proxy at signal.<domain>, for people where Signal is blocked (needs Cloudflare).";
    homepage = "https://github.com/signalapp/Signal-TLS-Proxy";
    health = null; # not HTTP: TLS passthrough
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
      # cert-manager issues a Let's Encrypt cert for signal.<domain> via DNS-01.
      # Signal app verifies this cert normally (CA chain), not via pinning —
      # pinning only applies to Signal's own servers, not user-configured proxies.
      certificateResource = {
        apiVersion = "cert-manager.io/v1";
        kind = "Certificate";
        metadata = {
          name = "signal-proxy-tls";
          namespace = vars.namespaces.signalProxy;
        };
        spec = {
          dnsNames = [ "signal.${vars.domain}" ];
          secretName = "signal-proxy-tls";
          issuerRef = {
            kind = "ClusterIssuer";
            name = vars.tls.defaultIssuer;
          };
        };
      };

      configMapResource = {
        apiVersion = "v1";
        kind = "ConfigMap";
        metadata = {
          name = "signal-proxy-config";
          namespace = vars.namespaces.signalProxy;
        };
        # Two-server architecture matching Signal's official proxy:
        # 1. Port 443: terminates outer TLS (presents signal.<domain> cert),
        #    forwards raw decrypted bytes to loopback port 4433.
        # 2. Port 4433: uses ssl_preread to read the INNER TLS ClientHello SNI
        #    that Signal sends as application data, then routes that inner TLS
        #    stream as-is to the correct Signal backend. No re-encryption —
        #    the inner TLS is a direct tunnel between Signal app and Signal servers.
        data."nginx.conf" = ''
          error_log /dev/stderr info;

          events {
            worker_connections 4096;
          }

          stream {
            log_format proxy '$remote_addr [$time_local] $protocol $status '
                             '$bytes_sent $bytes_received $session_time';
            access_log /dev/stdout proxy;

            resolver 1.1.1.1 8.8.8.8 valid=300s;
            resolver_timeout 10s;

            # Outer TLS termination — decrypts Signal's outer TLS layer.
            server {
              listen 443 ssl;
              ssl_certificate /etc/ssl/signal/tls.crt;
              ssl_certificate_key /etc/ssl/signal/tls.key;
              ssl_protocols TLSv1.2 TLSv1.3;
              proxy_pass 127.0.0.1:4433;
              proxy_connect_timeout 30s;
              proxy_timeout 600s;
            }

            # Route inner TLS by SNI to the correct Signal service.
            map $ssl_preread_server_name $signal_upstream {
              chat.signal.org          chat.signal.org:443;
              storage.signal.org       storage.signal.org:443;
              cdn.signal.org           cdn.signal.org:443;
              cdn2.signal.org          cdn2.signal.org:443;
              cdn3.signal.org          cdn3.signal.org:443;
              cdsi.signal.org          cdsi.signal.org:443;
              contentproxy.signal.org  contentproxy.signal.org:443;
              grpc.chat.signal.org     grpc.chat.signal.org:443;
              sfu.voip.signal.org      sfu.voip.signal.org:443;
              svr2.signal.org          svr2.signal.org:443;
              svrb.signal.org          svrb.signal.org:443;
              updates.signal.org       updates.signal.org:443;
              updates2.signal.org      updates2.signal.org:443;
              default                  127.0.0.1:9;
            }

            server {
              listen 4433;
              ssl_preread on;
              proxy_pass $signal_upstream;
              proxy_connect_timeout 30s;
              proxy_timeout 600s;
            }
          }
        '';
      };

      deploymentResource = {
        apiVersion = "apps/v1";
        kind = "Deployment";
        metadata = {
          name = "signal-proxy";
          namespace = vars.namespaces.signalProxy;
        };
        spec = {
          # No `replicas`: the HPA owns it. Setting it here made every Argo sync
          # bounce the Deployment 1 -> 2 -> 1.
          selector.matchLabels.app = "signal-proxy";
          template = {
            metadata.labels.app = "signal-proxy";
            spec = {
              automountServiceAccountToken = false;
              containers = [
                {
                  name = "signal-proxy";
                  image = images.nginx;
                  securityContext.allowPrivilegeEscalation = false;
                  ports = [
                    {
                      name = "tcp";
                      containerPort = 443;
                      protocol = "TCP";
                    }
                  ];
                  volumeMounts = [
                    {
                      name = "config";
                      mountPath = "/etc/nginx/nginx.conf";
                      subPath = "nginx.conf";
                    }
                    {
                      name = "tls";
                      mountPath = "/etc/ssl/signal";
                      readOnly = true;
                    }
                  ];
                  resources = {
                    requests = {
                      cpu = "10m";
                      memory = "16Mi";
                    };
                    limits = {
                      cpu = "100m";
                      memory = "64Mi";
                    };
                  };
                }
              ];
              volumes = [
                {
                  name = "config";
                  configMap.name = "signal-proxy-config";
                }
                {
                  name = "tls";
                  secret.secretName = "signal-proxy-tls";
                }
              ];
            };
          };
        };
      };

      # ClusterIP — external access goes through nginx ingress ssl-passthrough
      serviceResource = {
        apiVersion = "v1";
        kind = "Service";
        metadata = {
          name = "signal-proxy";
          namespace = vars.namespaces.signalProxy;
        };
        spec = {
          type = "ClusterIP";
          selector.app = "signal-proxy";
          ports = [
            {
              name = "tcp";
              port = 443;
              targetPort = 443;
              protocol = "TCP";
            }
          ];
        };
      };

      # nginx ingress passes raw TLS stream to signal-proxy based on SNI.
      # No TLS termination here — signal-proxy handles the forwarding.
      # The gateway passes the TLS stream for signal.<domain> through untouched
      # (a passthrough listener), so the proxy presents its own certificate.
      routeResource = {
        apiVersion = "gateway.networking.k8s.io/v1";
        kind = "TLSRoute";
        metadata = {
          name = "signal-proxy";
          namespace = vars.namespaces.signalProxy;
        };
        spec = {
          parentRefs = [
            {
              inherit (vars.gateway) name namespace;
              sectionName = vars.gateway.passthroughListener "signal.${vars.domain}";
            }
          ];
          hostnames = [ "signal.${vars.domain}" ];
          rules = [
            {
              backendRefs = [
                {
                  name = "signal-proxy";
                  port = 443;
                }
              ];
            }
          ];
        };
      };
      hpaResource = {
        apiVersion = "autoscaling/v2";
        kind = "HorizontalPodAutoscaler";
        metadata = {
          name = "signal-proxy";
          namespace = vars.namespaces.signalProxy;
        };
        spec = {
          scaleTargetRef = {
            apiVersion = "apps/v1";
            kind = "Deployment";
            name = "signal-proxy";
          };
          minReplicas = 1;
          maxReplicas = 5;
          metrics = [
            {
              type = "Resource";
              resource = {
                name = "memory";
                target = {
                  type = "Utilization";
                  averageUtilization = 75;
                };
              };
            }
            {
              type = "Resource";
              resource = {
                name = "cpu";
                target = {
                  type = "Utilization";
                  averageUtilization = 70;
                };
              };
            }
          ];
        };
      };
    in
    {
      # Signal clients verify the proxy's certificate against public CAs and need
      # public DNS, so this only runs with Cloudflare enabled.
      applications.signal-proxy = lib.mkIf vars.features.signalProxy {
        namespace = vars.namespaces.signalProxy;
        syncWave = 4;
        yamls = map builtins.toJSON [
          certificateResource
          configMapResource
          deploymentResource
          serviceResource
          routeResource
          hpaResource
        ];
      };

      nixlab.gateway.passthroughHosts = lib.optional vars.features.signalProxy "signal.${vars.domain}";
    };
}
