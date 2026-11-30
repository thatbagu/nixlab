# Single sign-on (Authelia, LLDAP and the apps that log in through them).
{
  baseVars,
  expect,
  is,
  labs,
  lib,
  mkTestLab,
  object,
  pkgs,
  secretsScript,
  variants,
}:

{
  # Single sign-on.
  sso =
    let
      configMap = (object labs.sso "wireguard" "ConfigMap" "wireguard-config").data;
      containers =
        map (c: c.name)
          (object labs.sso "wireguard" "Deployment" "wireguard").spec.template.spec.containers;
      nc = builtins.toJSON (object labs.sso "nextcloud" "ConfigMap" "nextcloud-hooks").data;
      ncConfig = builtins.toJSON (object labs.default "nextcloud" "ConfigMap" "nextcloud-config").data;
      dex = builtins.fromJSON configMap."dex.yaml";
      nextcloudEnv = builtins.toJSON labs.sso.nixidyEnv.config.applications.nextcloud.helm.releases.nextcloud.values.nextcloud.extraEnv;
    in
    expect "sso" [
      (is (lib.elem "dex" containers && lib.elem "caddy" containers) "Dex and Caddy run in the VPN pod")
      (is (
        lib.hasInfix "PostUp = iptables -N WG-PEERS 2>/dev/null || iptables -F WG-PEERS"
          configMap."wg0.conf.template"
        && !lib.hasInfix "PostUp = iptables -A FORWARD" configMap."wg0.conf.template"
      ) "wg0's rules survive a container restart in the same pod (added only if missing)")
      (is (dex.web.http == "127.0.0.1:5556") "Dex only listens on localhost")
      (is (dex.issuer == "https://auth.yourdomain.example.com") "the issuer is auth.<domain>")
      (is
        (
          let
            hooks = builtins.toJSON (object labs.sso "nextcloud" "ConfigMap" "nextcloud-hooks").data;
          in
          lib.hasInfix "allow_local_remote_servers --value=true" hooks
          && lib.hasInfix "/.well-known/openid-configuration && break" hooks
        )
        "single sign-on: Nextcloud may reach Dex (a cluster address) and waits for it before setting the provider up"
      )
      (is
        (
          let
            caddy =
              lib.findFirst (c: c.name == "caddy") null
                (object labs.default "wireguard" "Deployment" "wireguard").spec.template.spec.containers;
          in
          lib.hasInfix "certificate renewed: restarting Caddy" (lib.concatStringsSep " " caddy.command)
        )
        "the VPN proxy picks up a renewed certificate (Caddy reads it only at start, and its admin API is off)"
      )
      (is
        (
          let
            hooks = builtins.toJSON (object labs.default "nextcloud" "ConfigMap" "nextcloud-hooks").data;
          in
          lib.hasInfix "occ app:disable user_oidc" hooks && lib.hasInfix "user_saml" hooks
        )
        "Nextcloud without single sign-on turns user_oidc off (after SSO was on, it would send everyone to Dex, which is gone)"
      )
      (is (lib.hasInfix "'overwrite.cli.url' => 'https://nextcloud.yourdomain.example.com'" ncConfig) "Nextcloud knows its own address outside requests (not the chart's localhost)")
      (is (
        map (c: c.id) dex.staticClients == [
          "grafana"
          "nextcloud"
        ]
      ) "Nextcloud and sso.clients are registered")
      (is (lib.all (h: lib.hasInfix "request_header -${h}\n" configMap.Caddyfile) [
        "X-Remote-User"
        "X-Remote-User-Id"
        "X-Remote-User-Name"
        "X-Remote-User-Email"
        "X-Remote-Group"
      ]) "Caddy strips every identity header Dex reads from a client (not only X-Remote-User)")
      (is (
        lib.hasInfix "remote_ip 10.0.100.2" configMap.Caddyfile
        && lib.hasInfix ''header_up X-Remote-User "alice"'' configMap.Caddyfile
      ) "Caddy vouches for VPN users by address")
      (is (!lib.hasInfix "X-Remote-Auth" configMap.Caddyfile) "no header-SSO secret with OIDC")
      (is (
        let
          block = lib.head (
            lib.splitString "}" (lib.elemAt (lib.splitString "@nextcloud {" configMap.Caddyfile) 1)
          );
        in
        lib.hasInfix "host nextcloud.yourdomain.example.com" block
        && lib.hasInfix "remote_ip 10.0.100.2" block
        && !lib.hasInfix "10.0.100.3" block
        && lib.hasInfix "No Nextcloud account for this VPN user\" 403" configMap.Caddyfile
      ) "Nextcloud only for VPN users with nextcloudUser (bob, without one, gets a 403 and no account)")
      (is
        (
          let
            renders =
              admin:
              (builtins.tryEval
                (mkTestLab (
                  lib.recursiveUpdate variants.sso {
                    overrides.wireguardUsers.admin = baseVars.wireguardUsers.bob // { ip = "10.0.100.4"; } // admin;
                  }
                )).nixidyEnv.environmentPackage.drvPath
              ).success;
          in
          !(renders { }) && renders { nextcloudUser = "admin"; }
        )
        "a VPN user named admin isn't Nextcloud's admin unless nextcloudUser says so (refused without it)"
      )
      (is (
        !(builtins.tryEval
          (mkTestLab (
            lib.recursiveUpdate variants.sso { overrides.wireguardUsers.alice.nextcloudUser = "bob"; }
          )).nixidyEnv.environmentPackage.drvPath
        ).success
      ) "a VPN user named like another's nextcloudUser is refused")
      (is (
        lib.hasInfix "user_oidc:provider" nc
        && lib.hasInfix "security:certificates:import" nc
        && !lib.hasInfix "saml:config:set" nc
      ) "Nextcloud uses user_oidc (and trusts the internal CA), not user_saml")
      (is (lib.elem "auth.yourdomain.example.com"
        (object labs.sso "wireguard" "Certificate" "nextcloud-tls").spec.dnsNames
      ) "the proxy's certificate covers auth.<domain>")
      (is
        (
          lib.hasInfix "sso-nextcloud-client-secret" (secretsScript labs.sso)
          && lib.hasInfix "nextcloud/sso-nextcloud (nextcloud/sso-nextcloud): client-secret sso_nextcloud_client_secret" (
            secretsScript labs.sso
          )
          && !lib.hasInfix "nextcloud-sso-secret" (secretsScript labs.sso)
        )
        "the OIDC client secret is pushed (Nextcloud's through the generic path: sso-nextcloud), the header-SSO secret isn't"
      )
      (is (lib.hasInfix "sso-nextcloud" nextcloudEnv) "Nextcloud reads its client secret from sso-nextcloud")
    ];

  # Single sign-on for the catalog's apps (meta.sso) and client secrets for
  # every client.
  sso-apps =
    let
      overrides = lib.recursiveUpdate variants.sso.overrides {
        apps = {
          forgejo.enable = true;
          vaultwarden.enable = true;
        };
      };
      lab = mkTestLab { inherit overrides; };
      withoutForgejo = mkTestLab {
        overrides = lib.recursiveUpdate overrides { apps.forgejo.sso = false; };
      };
      dexOf = l: builtins.fromJSON (object l "wireguard" "ConfigMap" "wireguard-config").data."dex.yaml";
      dex = dexOf lab;
      client = id: lib.findFirst (c: c.id == id) null dex.staticClients;
      dexEnv =
        l:
        (lib.findFirst (c: c.name == "dex") null
          (object l "wireguard" "Deployment" "wireguard").spec.template.spec.containers
        ).env;
      envFrom = l: name: lib.findFirst (e: e.name == name) null (dexEnv l);
      pod = l: (object l "forgejo" "Deployment" "forgejo").spec.template.spec;
      forgejoPod = pod lab;
      container = lib.head forgejoPod.containers;
      inherit (lab.nixidyEnv.config.nixlab.secrets) values;
      # The settings the catalog's images are built with (catalog.nix).
      settings =
        name:
        (lib.findFirst (a: a.name == name) null
          (import ../../modules/k8s/catalog.nix {
            inherit lib;
            userVars = lib.recursiveUpdate baseVars overrides;
          }).kubernetesApps
        ).settings;
      c = (import ../../lib { inherit lib; }).catalog;
      translated =
        name:
        c.translate {
          inherit pkgs name;
          stateVersion = "26.05";
          nixos = c.nixosOf name (settings name);
        };
      unit = name: u: (lib.findFirst (x: x.name == u) null (translated name).graph.units).svc;
      oneshot = unit "forgejo" "forgejo-sso";
      # (The entries' own settings, before the module system.)
      forgejoSettings = (c.entries.forgejo.native.nixos (settings "forgejo")).services.forgejo.settings;
      vaultwarden =
        (c.entries.vaultwarden.native.nixos (settings "vaultwarden")).services.vaultwarden.config;
      refused =
        changes:
        !(builtins.tryEval
          (mkTestLab { overrides = lib.recursiveUpdate overrides changes; })
          .nixidyEnv.environmentPackage.drvPath
        ).success;
      cloudflareLab = mkTestLab {
        overrides = lib.recursiveUpdate overrides { cloudflare.enable = true; };
      };
    in
    expect "sso-apps" [
      (is
        (
          client "forgejo" == {
            id = "forgejo";
            name = "forgejo";
            redirectURIs = [ "https://forgejo.yourdomain.example.com/user/oauth2/VPN/callback" ];
            secretEnv = "SSO_FORGEJO_CLIENT_SECRET";
          }
          &&
            (client "vaultwarden").redirectURIs == [
              "https://vaultwarden.yourdomain.example.com/identity/connect/oidc-signin"
            ]
        )
        "a catalog app with SSO is a Dex client: its name, its host's redirect paths, its secret from the environment"
      )
      (is (
        envFrom lab "SSO_FORGEJO_CLIENT_SECRET" == {
          name = "SSO_FORGEJO_CLIENT_SECRET";
          valueFrom.secretKeyRef = {
            name = "wireguard-secrets";
            key = "sso-forgejo-client-secret";
          };
        }
      ) "Dex reads the app's generated secret from wireguard-secrets")
      (is
        (
          (client "grafana").secretEnv == "SSO_GRAFANA_CLIENT_SECRET"
          && envFrom lab "SSO_GRAFANA_CLIENT_SECRET" != null
          && lib.hasInfix "grafana/sso-grafana (grafana/sso-grafana): client-secret sso_grafana_client_secret" (
            secretsScript lab
          )
        )
        "your own sso.clients get a secret too: in Dex's environment, and in sso-<id> in their namespace (the known issue)"
      )
      (is (
        lib.all
          (n: values ? ${n} && values.${n}.source.generate == "hex" && values.${n}.source.length == 32)
          [
            "sso_forgejo_client_secret"
            "sso_grafana_client_secret"
            "sso_nextcloud_client_secret"
          ]
        && lib.length values.sso_forgejo_client_secret.uses == 2
      ) "each client's secret is generated (nixlab secrets sync), one value in two Secrets")
      (is (
        lib.hasInfix "forgejo/sso-forgejo (forgejo/sso-forgejo): client-secret" (secretsScript lab)
        && lib.hasInfix "sso-forgejo-client-secret" (secretsScript lab)
      ) "the app's Secret (sso-forgejo) and Dex's copy are declared")
      (is (
        lib.any (v: v.name == "sso" && v.secret.secretName == "sso-forgejo") forgejoPod.volumes
        && lib.any (m: m.name == "sso" && m.mountPath == "/nixlab/sso") container.volumeMounts
        &&
          (settings "forgejo").sso == {
            issuer = "https://auth.yourdomain.example.com";
            clientId = "forgejo";
            secretFile = "/nixlab/sso/client-secret";
          }
      ) "the app gets the issuer, its client id and the secret as a file")
      (is (
        oneshot.serviceConfig.LoadCredential == "client-secret:/nixlab/sso/client-secret"
        && lib.all (f: lib.hasInfix f oneshot.script) [
          "admin auth add-oauth"
          "admin auth update-oauth --id"
          "--name VPN --provider openidConnect --key forgejo"
          "--secret \"$secret\""
          "--auto-discover-url https://auth.yourdomain.example.com/.well-known/openid-configuration"
          "--scopes openid --scopes profile --scopes email"
          "$CREDENTIALS_DIRECTORY/client-secret"
        ]
        && (translated "forgejo").problems == [ ]
      ) "Forgejo: a oneshot adds (or updates) the VPN login source, the secret from its credential")
      (is
        (
          forgejoSettings.oauth2_client.ENABLE_AUTO_REGISTRATION
          && forgejoSettings.service.ALLOW_ONLY_EXTERNAL_REGISTRATION
          && !forgejoSettings.service.DISABLE_REGISTRATION
        )
        "Forgejo: VPN users get an account at their first SSO login, even with signups = false (only through SSO)"
      )
      (is (
        vaultwarden.SSO_ENABLED
        && vaultwarden.SSO_AUTHORITY == "https://auth.yourdomain.example.com"
        && vaultwarden.SSO_CLIENT_ID == "vaultwarden"
        && vaultwarden.SSO_CLIENT_SECRET_FILE == "/run/credentials/vaultwarden.service/client-secret"
        &&
          (unit "vaultwarden" "vaultwarden").serviceConfig.LoadCredential
          == "client-secret:/nixlab/sso/client-secret"
        && (translated "vaultwarden").problems == [ ]
      ) "Vaultwarden: its SSO settings, the secret from its credential")
      (is (
        (dexOf withoutForgejo).staticClients != [ ]
        && !(lib.any (c: c.id == "forgejo") (dexOf withoutForgejo).staticClients)
        && envFrom withoutForgejo "SSO_FORGEJO_CLIENT_SECRET" == null
        && !(lib.any (v: v.name == "sso") (pod withoutForgejo).volumes)
        && !lib.hasInfix "sso-forgejo" (secretsScript withoutForgejo)
      ) "apps.forgejo.sso = false: no client, no secret, no mount")
      (is
        (
          (object lab "wireguard" "ConfigMap" "coredns-custom").data."nixlab-sso.override"
          == "rewrite name exact auth.yourdomain.example.com wireguard-proxy.wireguard-system.svc.cluster.local answer auto"
          && object lab "wireguard" "Service" "wireguard-proxy" != null
          &&
            lib.elem "auth.yourdomain.example.com"
              (object lab "wireguard" "Certificate" "nextcloud-tls").spec.dnsNames
        )
        "pods reach the issuer: auth.<domain> resolves to the VPN pod's Caddy in the cluster, with a certificate for it"
      )
      (is
        (
          lib.any (e: e.name == "SSL_CERT_FILE" && e.value == "/nixlab/ca/ca-bundle.crt") container.env
          && lib.hasInfix "/sso-ca/ca.crt > /nixlab/ca/ca-bundle.crt" (
            lib.concatStringsSep " " (lib.head forgejoPod.initContainers).command
          )
          && object lab "forgejo" "Certificate" "sso-ca" != null
          && !((pod cloudflareLab) ? initContainers)
        )
        "with the internal CA, the app trusts Dex's certificate (its CA joined to the image's bundle); with Let's Encrypt, nothing to add"
      )
      (is (lib.hasInfix ''header_up X-Remote-User-Email "alice@auth.yourdomain.example.com"''
        (object lab "wireguard" "ConfigMap" "wireguard-config").data.Caddyfile
      ) "the email claim is a valid address (Forgejo and Vaultwarden make accounts from it)")
      (is (refused {
        sso.clients = [
          {
            id = "grafana";
            redirectURIs = [ "https://g/" ];
            secretEnv = "X";
          }
        ];
      }) "sso.clients.<id>.secretEnv is refused (nixlab generates the secret)")
      (is (refused {
        sso.clients = [
          {
            id = "forgejo";
            redirectURIs = [ "https://g/" ];
          }
        ];
      }) "a client named like a catalog app with SSO is refused")
      (is (refused {
        apps.jellyfin = {
          enable = true;
          sso = true;
        };
      }) "apps.<name>.sso = true for an app without SSO is refused")
      (is (refused {
        apps.forgejo.runtime = "native";
        apps.forgejo.sso = true;
      }) "apps.<name>.sso = true natively is refused (Kubernetes only)")
    ];
}
