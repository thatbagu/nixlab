# Dex (sso.provider = "dex", the default: modules/core/sso/providers/dex/
# contract.nix), in the VPN pod: Dex (OIDC provider) runs in this pod,
# listening on localhost only: nothing but Caddy can reach it. Caddy strips
# identity headers from every request and sets X-Remote-User itself, only
# for requests from a known VPN address; Dex's authproxy connector turns
# that into an OIDC login. Apps' server-side calls (token exchange) reach
# Caddy through the wireguard-proxy Service and get no identity. Who each
# VPN address signs in as (wireguardUsers.<name>.ssoUser) is the VPN's
# (core/vpn/); here, Dex's config and container, Caddy's single sign-on
# site, and the in-cluster route to it. Imported by
# modules/k8s/platform/vpn/default.nix (its `sso`), applied with the VPN's
# own values, Dex's clients and its secrets.
{
  lib,
  vars,
  vpn,
  clients,
  dexSecrets,
  images,
  # core/sso/default.nix's clientsAreFirstParty: every client here is
  # nixlab's own, so nobody sees Dex's approval screen (its caller,
  # modules/k8s/platform/vpn/default.nix, reads the shared contract data
  # instead of this file hardcoding it).
  clientsAreFirstParty,
  # nixlab.net (its caller's own), for the CoreDNS rewrite target below.
  net,
}:

let
  inherit (lib)
    filterAttrs
    mapAttrsToList
    concatStringsSep
    ;

  matcherName = name: builtins.replaceStrings [ "-" ] [ "_" ] name;
in
{
  dexConfig = builtins.toJSON {
    # Its own issuer, the same for every client (contract.nix's issuer,
    # ignoring the client id): never vars.sso.issuer, which takes one (a
    # provider whose issuer is per-client, Kanidm's, has none to give here).
    issuer = "https://${vars.sso.host}";
    storage.type = "memory"; # sessions are cheap to redo: login is automatic on the VPN
    web.http = "127.0.0.1:5556";
    enablePasswordDB = false;
    oauth2 = {
      skipApprovalScreen = clientsAreFirstParty;
      responseTypes = [ "code" ];
    };
    connectors = [
      {
        type = "authproxy";
        id = "vpn";
        name = "VPN";
        config.userHeader = "X-Remote-User";
      }
    ];
    # Every client: a public one has no secret; any other reads its
    # generated one from Dex's environment (dexEnv).
    staticClients = mapAttrsToList (
      id: c:
      {
        inherit id;
        inherit (c) name redirectURIs;
      }
      // (if c.public then { public = true; } else { secretEnv = vars.sso.secretEnv id; })
    ) clients;
  };

  # Caddy's Caddyfile with single sign-on: its site (auth.<domain>), then
  # the vpn apps' (caddy.nix).
  caddyfile =
    {
      caddyGlobal,
      tlsOf,
      vpnSites,
    }:
    ''
      ${caddyGlobal}
      :443 {
        ${tlsOf "sso-tls"}
        header Strict-Transport-Security "max-age=15552000"
        # Identity headers never come from a client, only from below: the one
        # Caddy sets, and every other one Dex's authproxy connector reads
        # (absent, Dex derives them from X-Remote-User).
        request_header -X-Remote-User
        request_header -X-Remote-User-Id
        request_header -X-Remote-User-Name
        request_header -X-Remote-User-Email
        request_header -X-Remote-Group
        request_header -X-Remote-Groups

      ${concatStringsSep "\n" (
        map (u: ''
          @auth_${matcherName u.name} {
            host ${vpn.sso.host}
            remote_ip ${u.address}
          }
          handle @auth_${matcherName u.name} {
            reverse_proxy 127.0.0.1:5556 {
              header_up X-Remote-User "${u.ssoUser}"
              # An address under auth.<domain>, never a mailbox: apps that
              # make accounts from the email claim (Forgejo, Vaultwarden)
              # need a valid one; Dex would send the bare name.
              header_up X-Remote-User-Email "${u.ssoUser}@${vpn.sso.host}"
            }
          }
        '') vpn.users
      )}
        # Anyone else (apps exchanging codes, unknown peers): no identity.
        @auth host ${vpn.sso.host}
        handle @auth {
          reverse_proxy 127.0.0.1:5556
        }
        handle {
          respond "Not found" 404
        }
      }
      ${vpnSites}
    '';

  # The OIDC provider, reachable only through Caddy (localhost).
  container = {
    name = "dex";
    image = images.dex;
    args = [
      "dex"
      "serve"
      "/etc/dex/dex.yaml"
    ];
    # Each confidential client's secret, from its copy for Dex (dex-client-<id>,
    # or wireguard-secrets in labs from before: platform/core/secrets.nix).
    env = mapAttrsToList (id: _: {
      name = vars.sso.secretEnv id;
      valueFrom.secretKeyRef = {
        inherit (dexSecrets.${id}) name key;
      };
    }) (filterAttrs (_: c: !c.public) clients);
    resources = {
      requests = {
        cpu = "10m";
        memory = "32Mi";
      };
      limits.memory = "128Mi";
    };
    volumeMounts = [
      {
        name = "dex-config";
        mountPath = "/etc/dex";
      }
    ];
  };

  volume = {
    name = "dex-config";
    configMap = {
      name = "wireguard-config";
      items = [
        {
          key = "dex.yaml";
          path = "dex.yaml";
        }
      ];
    };
  };

  # In-cluster route to Caddy, for apps' server-side OIDC calls (token
  # exchange, discovery); they get no identity there. Inside the cluster,
  # auth.<domain> resolves to that Service (k3s' CoreDNS reads custom rules
  # from the coredns-custom ConfigMap).
  resources = [
    {
      apiVersion = "v1";
      kind = "Service";
      metadata = {
        name = "wireguard-proxy";
        namespace = vars.namespaces.wireguard;
      };
      spec = {
        selector = {
          app = "wireguard";
        };
        ports = [
          {
            name = "https";
            port = 443;
            targetPort = 443;
            protocol = "TCP";
          }
        ];
      };
    }
    {
      apiVersion = "v1";
      kind = "ConfigMap";
      metadata = {
        name = "coredns-custom";
        namespace = "kube-system";
      };
      data."nixlab-sso.override" = "rewrite name exact ${vars.sso.host} ${
        net.serviceHost {
          name = "wireguard-proxy";
          namespace = vars.namespaces.wireguard;
        }
      } answer auto";
    }
  ];
}
