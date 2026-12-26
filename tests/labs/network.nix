# The network/gateway area: the pod network (Cilium vs. the default),
# exposure levels, the edge proxy, VPN egress, and single sign-on.
{
  lib,
  allLayersOff,
  whoamiApp,
  nativeApp,
  authApps,
  testImages,
  gatewayVmApp,
  baseVars,
}:

let
  # net (nixlab.net, at its real call sites): tests/ aren't scanned by
  # no-cross-imports, so this is the direct import. edge.tcp's target is
  # free text, but this one names a real in-cluster Service, built the
  # same way nixlab would.
  net = import ../../lib/network/net.nix { inherit lib; };
  ssoVmOverrides = allLayersOff // {
    vpn.enable = true;
    certManager.enable = true;
    sso = {
      enable = true;
      clients = [
        {
          id = "vm-test";
          public = true;
          redirectURIs = [ "http://localhost/callback" ];
        }
        # A confidential one: its generated secret is in Dex's environment
        # and in the Secret vm-secret/sso-vm-secret (tests/vm/secrets/k8s).
        {
          id = "vm-secret";
          redirectURIs = [ "http://localhost/callback" ];
        }
      ];
    };
  };

  # The Authelia SSO VM test's setup: the VPN, cert-manager, and the
  # gateway (metallb, ingress) for the forward-auth test (an app behind
  # the login, apps/auth.nix) - unlike ssoVmOverrides, which Dex doesn't
  # need (its login is only over the VPN).
  ssoAutheliaVmOverrides = allLayersOff // {
    vpn.enable = true;
    certManager.enable = true;
    metallb.enable = true;
    ingress.enable = true;
    sso = {
      enable = true;
      provider = "authelia";
      inherit (ssoVmOverrides.sso) clients;
    };
  };

  # Kanidm instead of Dex: its own login (a generated password, no second
  # factor required), and the generic oauth2-proxy in front of apps (its
  # own forward-auth is null, like Dex's: apps.<name>.auth needs a public
  # provider of its own, here shaped like Kanidm's issuer, denial only -
  # the same scope tests/vm/auth.nix's GitHub already covers).
  ssoKanidmVmOverrides = allLayersOff // {
    vpn.enable = true;
    certManager.enable = true;
    metallb.enable = true;
    ingress.enable = true;
    sso = {
      enable = true;
      provider = "kanidm";
      # Kanidm requires MFA by default (sso.requireMfa, default true):
      # this lab's identities only ever get a generated password
      # (kanidm-set-passwords, kubernetes.nix), never a passkey/TOTP of
      # their own, so the default would reject committing it
      # (CU0004SessionInconsistent, "MfaRequired"). Relaxed here only,
      # never by touching Kanidm's own credential_type_minimum any other
      # way; a real lab leaves it on (docs/sso.md).
      requireMfa = false;
      # The generic oauth2-proxy (apps/auth.nix) is its own client too,
      # its id the oauth2-proxy Secret's existing client-id (tests/vm/
      # secrets/k8s/auth/oauth2-proxy.yaml, "test-client-id": shared with
      # tests/vm/auth.nix's GitHub client id, an opaque test value
      # either way): Kanidm never accepts an admin-supplied secret, so
      # public (PKCE) like every other client here, with the login's own
      # redirect URI.
      clients = ssoVmOverrides.sso.clients ++ [
        {
          id = "test-client-id";
          public = true;
          redirectURIs = [ "https://login.yourdomain.example.com/oauth2/callback" ];
        }
      ];
    };
    auth = {
      provider = "oidc";
      oidcIssuer = "https://auth.yourdomain.example.com/oauth2/openid/test-client-id";
      allowedEmails = [ "alice@example.com" ];
    };
  };

  # The gateway VM test's setup: MetalLB, the gateway, cert-manager
  # (internal CA), the edge proxy and one web app. (The test network is
  # 192.168.1.0/24, so MetalLB's pool and gateway.address work as on a
  # real LAN.)
  gatewayVmOverrides = allLayersOff // {
    metallb.enable = true;
    ingress.enable = true;
    certManager.enable = true;
    edge.enable = true;
  };

  # Apps at each exposure level: lan (the default), public, none, vpn (every
  # VPN user, and only the family group), one under an edge.domains entry
  # (public by default), and native ones (lan, vpn).
  exposureApps =
    { nixlab, ... }:
    let
      whoami = whoamiApp nixlab;
    in
    {
      imports = [
        (whoami "private" { })
        (whoami "open" { exposure = "public"; })
        (whoami "hidden" { exposure = "none"; })
        (whoami "vault" { exposure = "vpn"; })
        (whoami "fam" {
          exposure = "vpn";
          vpnGroups = [ "family" ];
        })
        (whoami "site" { host = "blog.example.org"; })
        (nativeApp nixlab "nat" 8080 { })
        (nativeApp nixlab "natvpn" 8082 { exposure = "vpn"; })
      ];
    };

  # The status page's VM test: the gateway (it needs one), the status page,
  # an app that works and one that never answers (wrong port).
  statusPageVm = {
    overrides = allLayersOff // {
      metallb.enable = true;
      ingress.enable = true;
      statusPage.enable = true;
      nodes.tmaster.address = "192.168.1.1";
    };
    extraAppModules = [
      (
        { lib, nixlab, ... }:
        lib.mkMerge [
          (whoamiApp nixlab "works" { healthcheck = "/health"; })
          (whoamiApp nixlab "broken" { port = 81; })
        ]
      )
    ];
  };

  # The login's VM test: the gateway with the internal CA, an app behind the
  # login and one without.
  authVm = {
    overrides = allLayersOff // {
      metallb.enable = true;
      ingress.enable = true;
      certManager.enable = true;
      nodes.tmaster.address = "192.168.1.1";
      auth = {
        provider = "github";
        allowedEmails = [ "alice@example.com" ];
      };
    };
    extraAppModules = [ authApps ];
  };

  variants = {
    # Nothing at the old hardcoded addresses: another VPN subnet and LAN, an
    # ARM worker, users in the new subnet.
    custom-network.overrides = {
      vpn.subnet = "10.8.0.0/24";
      lan.subnet = "192.168.50.0/24";
      nodes.tworker.system = "aarch64-linux";
      wireguardUsers = {
        alice = baseVars.wireguardUsers.alice // {
          ip = "10.8.0.2";
        };
        bob = baseVars.wireguardUsers.bob // {
          ip = "10.8.0.3";
          allowedIPs = "10.8.0.0/24";
        };
      };
    };
    # Single sign-on, without Cloudflare (internal CA), with a catalog app
    # that has it (Nextcloud, as a NixOS image).
    sso.overrides = {
      apps.nextcloud = {
        enable = true;
        nixosImage = true;
      };
      sso = {
        enable = true;
        clients = [
          {
            id = "grafana";
            redirectURIs = [ "https://grafana.yourdomain.example.com/login/generic_oauth" ];
          }
        ];
      };
      cloudflare.enable = false;
    };
    # The single sign-on VM test's setup: just the VPN, cert-manager and Dex.
    sso-vm.overrides = ssoVmOverrides;
    # Authelia instead of Dex: its own login, and the forward-auth test
    # (an app behind the login).
    sso-authelia-vm = {
      overrides = ssoAutheliaVmOverrides;
      extraAppModules = [ authApps ];
    };
    # Kanidm instead of Dex: the same forward-auth test (an app behind the
    # login) as Authelia's lab, but through the generic oauth2-proxy
    # (Kanidm's forwardAuth is null, like Dex's).
    sso-kanidm-vm = {
      overrides = ssoKanidmVmOverrides;
      extraAppModules = [ authApps ];
    };
    # The gateway VM test's setup.
    gateway-vm = {
      overrides = gatewayVmOverrides;
      extraAppModules = [ gatewayVmApp ];
    };
    # Cilium as the pod network (and load balancer), with Traefik, and with
    # its own gateway. (Not on one machine: a validation error.)
    cilium.overrides = {
      network.stack = "cilium";
      nodes.tmaster.address = "192.168.1.10";
    };
    cilium-gateway = {
      overrides = {
        network.stack = "cilium";
        gateway.implementation = "cilium";
        nodes.tmaster.address = "192.168.1.10";
        # The lan apps' Gateway (exposure = "lan").
        lanGatewayIp = "192.168.1.195";
        edge.domains = [ "example.org" ];
      };
      extraAppModules = [ exposureApps ];
    };
    # Every exposure level, with Traefik (the default gateway).
    exposure = {
      overrides = {
        nodes.tmaster.address = "192.168.1.10";
        edge.domains = [ "example.org" ];
      };
      extraAppModules = [ exposureApps ];
    };
    status-page-vm = statusPageVm;
    auth-vm = authVm;
    auth = {
      overrides.auth = {
        provider = "github";
        allowedEmails = [ "alice@example.com" ];
      };
      extraAppModules = [ authApps ];
    };
    vpn-egress.extraAppModules = [
      (
        { nixlab, ... }:
        nixlab.webApp {
          name = "dl";
          image = testImages.alpine;
          port = 8080;
          vpnEgress = {
            provider = "mullvad";
            env = {
              VPN_TYPE = "wireguard";
              SERVER_COUNTRIES = "Netherlands";
            };
            secretEnv.WIREGUARD_PRIVATE_KEY = {
              secret = "dl-vpn";
              key = "private-key";
            };
          };
        }
      )
    ];
    # The edge proxy sharing :443 with the Telegram proxy, an extra domain
    # and TCP port, DDNS records in another zone, and the k3s tuning.
    edge.overrides = {
      apps.telegram-proxy.enable = true;
      apps.signal-proxy.enable = true;
      edge = {
        domains = [ "example.org" ];
        tcp."22" = "${
          net.serviceHost {
            name = "cv-tui";
            namespace = "cv";
          }
        }:2222";
      };
      cloudflare.ddns.records = [
        {
          name = "example.org";
          proxied = true;
        }
        {
          name = "www.example.org";
          zone = "example.org";
        }
        { name = "extra.yourdomain.example.com"; }
      ];
      k3s = {
        stableNodePasswords = true;
        leaderElection = {
          leaseDuration = "60s";
          renewDeadline = "40s";
        };
      };
    };
  };
in
{
  inherit
    ssoVmOverrides
    ssoAutheliaVmOverrides
    ssoKanidmVmOverrides
    gatewayVmOverrides
    exposureApps
    statusPageVm
    authVm
    variants
    ;
}
