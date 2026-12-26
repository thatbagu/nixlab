# The VPN on Kubernetes (vpn.enable): WireGuard in a pod of its own in the
# wireguard namespace, at vpn.address, with Caddy for the VPN-only sites and
# single sign-on beside it. Who the peers are, what each may reach, their
# client configs and the VPN-only sites are the VPN's, the same natively
# (core/vpn/); the pod's pieces, by concern:
#   wireguard.nix  the server config, the init container filling in its
#                  keys, the client configs, the WireGuard container
#   firewall.nix   the server config's iptables (forwarding, NAT, WG-PEERS)
#   caddy.nix      Caddy: the VPN-only sites, the certificates, the renewal
#                  watcher, the filter for sites whose certificate isn't
#                  there yet
#   `sso`          single sign-on: its provider's own kubernetesModule
#                  (core/sso/'s contract: Dex today), Caddy's auth.<domain>
#                  site, the in-cluster route to it
# This file puts them together: the ConfigMap, the Deployment, the Services,
# and single sign-on's clients (nixlab.sso.clients).
{
  lib,
  config,
  vars,
  nixlab,
  ...
}:

let
  # Its fixed LAN address, the network stack's way (k8s/backends/network/).
  lb = nixlab.network.lbService {
    ip = vars.ipPools.wireguard;
    sharingKey = "wireguard-svc";
  };

  # The VPN's shared values (core/vpn/).
  vpn = nixlab.core.vpn.for {
    derived = vars;
    nixidy = config;
    inherit (nixlab) net;
  };
  firewall = import ./firewall.nix { inherit vars vpn; };
  inherit (nixlab) images;
  wireguard = import ./wireguard.nix {
    inherit
      lib
      vars
      vpn
      firewall
      images
      nixlab
      ;
  };
  # Its provider (core/sso/: sso.provider), instead of this file asking
  # which one it is - but only the VPN pod's own (contract.nix standalone =
  # false, Dex's niche): a standalone provider (Authelia) deploys itself
  # (its kubernetes.nix, a module of the top-level evaluation: core/sso/
  # topLevelModules), never embedded here.
  ssoProvider = nixlab.core.sso.providers.${vars.ssoProvider};
  embedded = vpn.sso.enable && !ssoProvider.standalone;
  sso =
    if embedded then
      ssoProvider.kubernetesModule {
        inherit
          lib
          vars
          vpn
          images
          ;
        inherit (config.nixlab.sso) clients dexSecrets;
        inherit (nixlab.core.sso) clientsAreFirstParty;
        inherit (nixlab) net;
      }
    else
      null;
  caddy = import ./caddy.nix {
    inherit
      lib
      vars
      vpn
      sso
      images
      embedded
      ;
  };

  # ConfigMap with server template and client configs
  configMapResource = {
    apiVersion = "v1";
    kind = "ConfigMap";
    metadata = {
      name = "wireguard-config";
      namespace = vars.namespaces.wireguard;
    };
    data = {
      "wg0.conf.template" = wireguard.serverConfig;
    }
    // lib.optionalAttrs caddy.enable {
      "Caddyfile" = caddy.caddyfile;
    }
    // lib.optionalAttrs embedded {
      "dex.yaml" = sso.dexConfig;
    }
    // wireguard.clientConfigs;
  };

  pvcResource = {
    apiVersion = "v1";
    kind = "PersistentVolumeClaim";
    metadata = {
      name = "wireguard-data";
      namespace = vars.namespaces.wireguard;
    };
    spec = {
      accessModes = [ "ReadWriteOnce" ];
      storageClassName = vars.storageClass;
      resources = {
        requests = {
          storage = "1Gi";
        };
      };
    };
  };

  # WireGuard deployment
  deploymentResource = {
    apiVersion = "apps/v1";
    kind = "Deployment";
    metadata = {
      name = "wireguard";
      namespace = vars.namespaces.wireguard;
    };
    spec = {
      replicas = 1;
      strategy = {
        type = "Recreate";
      };
      selector = {
        matchLabels = {
          app = "wireguard";
        };
      };
      template = {
        metadata = {
          labels = {
            app = "wireguard";
          };
          # Peers and the Caddyfile are only read at pod start; roll the pod
          # whenever they change.
          annotations."checksum/config" = builtins.hashString "sha256" (
            builtins.toJSON configMapResource.data
          );
        };
        spec = {
          initContainers = [ wireguard.initContainer ];
          containers = [
            wireguard.container
          ]
          ++ lib.optional caddy.enable caddy.container
          ++ lib.optional embedded sso.container;
          volumes = [
            {
              name = "wireguard-data";
              persistentVolumeClaim = {
                claimName = "wireguard-data";
              };
            }
            {
              name = "config-template";
              configMap = {
                name = "wireguard-config";
              };
            }
            {
              name = "wireguard-secrets";
              secret = {
                secretName = vpn.keySecret;
              };
            }
            {
              name = "lib-modules";
              hostPath = {
                path = "/lib/modules";
                # NixOS has no /lib/modules (modules live in the Nix store); the node
                # loads the wireguard module itself (nixos/cluster/k3s.nix), so an
                # empty directory is enough here.
                type = "DirectoryOrCreate";
              };
            }
          ]
          ++ lib.optional embedded sso.volume
          ++ lib.optionals caddy.enable caddy.volumes;
        };
      };
    };
  };

  # The LoadBalancer Service: WireGuard's port at vpn.address.
  serviceResource = {
    apiVersion = "v1";
    kind = "Service";
    metadata = {
      name = "wireguard";
      namespace = vars.namespaces.wireguard;
      inherit (lb) annotations;
    };
    spec = {
      type = "LoadBalancer";
      inherit (lb) loadBalancerIP;
      selector = {
        app = "wireguard";
      };
      ports = [
        {
          name = "wireguard";
          inherit (vpn) port;
          targetPort = vpn.port;
          protocol = "UDP";
        }
      ];
    };
  };

in
{
  config.docs.services.vpn.summary =
    "WireGuard: your own VPN, per-user and per-group access, and single sign-on's Dex.";

  # Single sign-on's clients (sso.enable): your own (vars.nix sso.clients)
  # and the catalog apps' (each registers its own).
  options.nixlab.sso.clients = lib.mkOption {
    type = lib.types.attrsOf (
      lib.types.submodule (
        { name, ... }:
        {
          options = {
            name = lib.mkOption {
              type = lib.types.str;
              default = name;
              description = "The name Dex shows.";
            };
            redirectURIs = lib.mkOption {
              type = lib.types.listOf lib.types.str;
              description = "Where Dex may send the browser back with a code.";
            };
            public = lib.mkOption {
              type = lib.types.bool;
              default = false;
              description = "No client secret (an app that signs in with PKCE). Otherwise nixlab generates one: the Secret sso-<id>, key client-secret, in `namespace`.";
            };
            namespace = lib.mkOption {
              type = lib.types.str;
              default = name;
              description = "Where the app reads its client secret (the Secret sso-<id>).";
            };
          };
        }
      )
    );
    default = { };
    description = "OIDC clients registered with the selected identity provider, by client id.";
  };

  config.nixlab.sso.clients = lib.mkIf vars.features.sso (
    lib.listToAttrs (
      map (
        c:
        lib.nameValuePair c.id (
          {
            inherit (c) redirectURIs;
            public = c.public or false;
          }
          // lib.optionalAttrs (c ? name) { inherit (c) name; }
          // lib.optionalAttrs (c ? namespace) { inherit (c) namespace; }
        )
      ) vars.sso.clients
    )
  );

  config.applications.wireguard = lib.mkIf vars.layers.vpn {
    namespace = vars.namespaces.wireguard;
    syncWave = 4;
    yamls = map builtins.toJSON (
      [
        configMapResource
        pvcResource
        deploymentResource
        serviceResource
      ]
      ++ caddy.certificates
      ++ lib.optionals embedded sso.resources
    );
  };
}
