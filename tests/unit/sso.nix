# Single sign-on (Authelia, LLDAP and the apps that log in through them).
{
  baseVars,
  expect,
  is,
  labs,
  lib,
  mkTestLab,
  object,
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
          "nextcloud"
          "grafana"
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
      (is (
        object labs.sso "wireguard" "ConfigMap" "coredns-custom" != null
      ) "pods resolve auth.<domain> to the VPN pod")
      (is (
        lib.hasInfix "sso-nextcloud-client-secret" (secretsScript labs.sso)
        && !lib.hasInfix "nextcloud-sso-secret" (secretsScript labs.sso)
      ) "the OIDC client secret is pushed, the header-SSO secret isn't")
    ];

}
