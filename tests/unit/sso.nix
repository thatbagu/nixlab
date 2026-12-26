# Single sign-on (Dex and the apps that log in through it).
{
  baseVars,
  expect,
  is,
  labs,
  lib,
  mkTestLab,
  object,
  pkgs,
  refused,
  renders,
  typedVars,
  secretsScript,
  variants,
}:

let
  nixlabDeps = import ../nixlab-deps.nix { inherit lib; };
  coreSso = import ../../modules/core/sso { inherit lib; };
  providerDirs = lib.attrNames (builtins.readDir ../../modules/core/sso/providers);
  # forwardAuth's own `net` (nixlab.net, at its real call sites): tests/
  # aren't scanned by no-cross-imports, so this is the direct import.
  net = import ../../lib/network/net.nix { inherit lib; };

  # SSO's lower-level modules reach the lab only through the top-level
  # evaluation (step F, after DNS's pilot: tests/unit/core-dns.nix): its
  # settings, NixOS and nixidy modules are nixlab.modules.{vars,nixos,
  # nixidy}.sso there, and none of the files that used to import them
  # (modules/nixos/base/node.nix, modules/k8s/nixidy.nix through
  # platform/core/, modules/vars/options.nix) does any more - so removing
  # them from the top-level evaluation would remove them everywhere, not
  # leave a second way in.
  providersDir = ../../modules/core/sso/providers;
  filesOf =
    filename: names:
    lib.concatMap (
      p:
      lib.optional (builtins.pathExists (providersDir + "/${p}/${filename}")) (
        providersDir + "/${p}/${filename}"
      )
    ) names;
  top = (import ../../modules/core { inherit lib; }).top.config.nixlab;
  underSso = p: builtins.isPath p && lib.hasPrefix (toString ../../modules/core/sso) (toString p);
  nodeImports =
    (import ../../modules/nixos/base/node.nix {
      inherit lib;
      hostname = null;
      userVars = null;
      nodeVars = null;
    }).imports;
  nixidyImports =
    (import ../../modules/k8s/nixidy.nix {
      inherit lib;
      vars = null;
      config = { };
      appsDir = null;
      nixlab = {
        modulesIn = import ../../lib/helpers/modules-in.nix { inherit lib; };
        core = import ../../modules/core { inherit lib; };
        unfinished = [ ];
        catalogApps.modules = [ ];
      };
    }).imports;
  topLevelChecks = [
    (is
      (
        coreSso.topLevelModules == [ ../../modules/core/sso/options.nix ]
        ++ filesOf "native.nix" providerDirs
        ++ filesOf "kubernetes.nix" (lib.filter (p: coreSso.providers.${p}.standalone) providerDirs)
      )
      "modules/core/sso/default.nix's topLevelModules is exactly options.nix, then providers/*/native.nix, then every standalone provider's kubernetes.nix (in providers/'s own order)"
    )
    (is (!lib.elem (providersDir + "/dex/kubernetes.nix") coreSso.topLevelModules)
      "Dex's kubernetes.nix (not standalone: a function its one consumer, the VPN pod, applies) isn't a top-level module"
    )
  ]
  ++
    map
      (
        class:
        is (
          top.modules.${class} ? sso
        ) "the top-level evaluation has SSO's ${class} modules (nixlab.modules.${class}.sso)"
      )
      [
        "vars"
        "nixos"
        "nixidy"
      ]
  ++ [
    (is (!lib.any underSso nodeImports)
      "modules/nixos/base/node.nix imports nothing from modules/core/sso/ (SSO's NixOS modules come only through the top-level evaluation)"
    )
    (is (!lib.any underSso nixidyImports)
      "modules/k8s/nixidy.nix imports nothing from modules/core/sso/ (SSO's nixidy modules come only through the top-level evaluation)"
    )
    (is (!builtins.pathExists ../../modules/k8s/platform/core/sso.nix)
      "no modules/k8s/platform/core/sso.nix: a standalone provider's nixidy module comes only through the top-level evaluation, not its contract's kubernetesModule"
    )
    (is (
      !lib.hasInfix "core/sso" (builtins.readFile ../../modules/nixos/base/node.nix)
      && !lib.hasInfix "core/sso" (builtins.readFile ../../modules/k8s/nixidy.nix)
      && !lib.hasInfix "../core/sso/options.nix" (builtins.readFile ../../modules/vars/options.nix)
    ) "node.nix, nixidy.nix and modules/vars/options.nix don't name SSO's files")
  ];
in
{
  # Single sign-on behind one interface (modules/core/sso): the providers
  # contract itself, Dex its first and only provider today.
  sso-contract = expect "sso-contract" [
    (is (lib.all (impl: lib.all (f: impl ? ${f}) coreSso.interface) (
      lib.attrValues coreSso.providers
    )) "every SSO provider provides the whole interface (core/sso/default.nix)")
    (is (
      lib.attrNames coreSso.providers == lib.sort lib.lessThan providerDirs
    ) "sso.provider's enum is exactly the providers/ folders")
    (is (lib.all
      (
        p:
        lib.elem p.tier [
          "core"
          "standard"
        ]
      )
      (lib.attrValues coreSso.providers)
    ) "every SSO provider's tier is \"core\" or \"standard\" (core/sso/providers/<p>/contract.nix)")
    (is (
      lib.count (p: p.tier == "core") (lib.attrValues coreSso.providers) == 1
    ) "exactly one SSO provider is core")
    (is (
      coreSso.providers.authelia.tier == "core"
    ) "Authelia is SSO's core provider (sso.provider's default)")
    (is (lib.all
      (
        impl:
        lib.all (c: impl.capabilities ? ${c} && builtins.isBool impl.capabilities.${c}) coreSso.capabilities
      )
      (lib.attrValues coreSso.providers)
    ) "every provider declares every capability (native, mfa, passkeys, adminUi), as a bool")
    (is (
      let
        caps = coreSso.providers.dex.capabilities;
      in
      !caps.native && !caps.mfa && !caps.passkeys && !caps.adminUi
    ) "Dex: no runtime outside Kubernetes, no MFA, no passkeys, no admin UI of its own")
    (is (
      coreSso.providers.dex.forwardAuth null null == null
    ) "Dex has no forward-auth endpoint: apps.<name>.auth keeps the generic oauth2-proxy")
    (is ((typedVars baseVars).sso.provider == "authelia") "sso.provider defaults to \"authelia\"")
    (is (
      !coreSso.providers.dex.standalone && coreSso.providers.dex.nativeModule == null
    ) "Dex: the VPN pod's own, not a standalone deployment, no native deployment")
    (is (
      let
        caps = coreSso.providers.authelia.capabilities;
      in
      caps.native && caps.mfa && caps.passkeys && !caps.adminUi
    ) "Authelia: native (unlike Dex), MFA, passkeys, no admin UI of its own")
    (is (
      coreSso.providers.authelia.usersSource == "vpn" && coreSso.providers.authelia.standalone
    ) "Authelia: the VPN's own users, standalone (not the VPN pod's own)")
    (is
      (
        coreSso.providers.authelia.forwardAuth {
          kube = true;
          namespaces.authelia = "authelia";
        } net == net.serviceUrl {
          name = "authelia";
          namespace = "authelia";
          path = "/api/authz/forward-auth";
        }
      )
      "Authelia has its own forward-auth endpoint on Kubernetes: apps.<name>.auth uses it instead of oauth2-proxy"
    )
    (is (
      coreSso.providers.authelia.forwardAuth {
        kube = false;
        namespaces.authelia = "authelia";
      } net == "http://127.0.0.1:9091/api/authz/forward-auth"
    ) "...and natively, on its own node")
    (is (coreSso.providers.authelia.nativeModule != null) "Authelia has its own native deployment")
    (is (
      coreSso.providers.dex.requires { } == [
        "vpn"
        "certManager"
      ]
    ) "Dex: sso.enable needs vpn and certManager (it's the VPN pod's own, behind its certificate)")
    (is (
      coreSso.providers.authelia.requires { } == [ ]
    ) "Authelia: sso.enable needs neither (its users are data, its own TLS)")
  ];

  # Its modules come only through the top-level evaluation (step F).
  sso-top-level = expect "sso-top-level" topLevelChecks;

  # Single sign-on.
  sso =
    let
      configMap = (object labs.sso "wireguard" "ConfigMap" "wireguard-config").data;
      containers =
        map (c: c.name)
          (object labs.sso "wireguard" "Deployment" "wireguard").spec.template.spec.containers;
      dex = builtins.fromJSON configMap."dex.yaml";
    in
    expect "sso" [
      (is (lib.elem "dex" containers && lib.elem "caddy" containers) "Dex and Caddy run in the VPN pod")
      (is (
        lib.hasInfix "PostUp = iptables -N NIXLAB-WG-PEERS 2>/dev/null || iptables -F NIXLAB-WG-PEERS"
          configMap."wg0.conf.template"
        && !lib.hasInfix "PostUp = iptables -A FORWARD" configMap."wg0.conf.template"
      ) "wg0's rules survive a container restart in the same pod (added only if missing)")
      (is (dex.web.http == "127.0.0.1:5556") "Dex only listens on localhost")
      (is (dex.issuer == "https://auth.yourdomain.example.com") "the issuer is auth.<domain>")
      (is (
        let
          caddy =
            lib.findFirst (c: c.name == "caddy") null
              (object labs.sso "wireguard" "Deployment" "wireguard").spec.template.spec.containers;
        in
        lib.hasInfix "certificate renewed: reloading Caddy" (lib.concatStringsSep " " caddy.command)
      ) "the VPN proxy picks up a renewed certificate (a graceful reload through its admin socket)")
      (is (
        map (c: c.id) dex.staticClients == [
          # The login in front of Longhorn's UI (platform/core/web-uis.nix).
          "admin-login"
          "grafana"
          "nextcloud"
        ]
      ) "the catalog's Nextcloud, sso.clients and the web UIs' login are registered")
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
      (is
        (
          !lib.hasInfix "@nextcloud" configMap.Caddyfile
          && !lib.hasInfix "No Nextcloud account" configMap.Caddyfile
          && lib.hasInfix "nextcloud.yourdomain.example.com:443 {" configMap.Caddyfile
          && lib.hasInfix "tls /certs/vpn-nextcloud-yourdomain-example-com/" configMap.Caddyfile
        )
        "no Nextcloud special case in the VPN's Caddy: the catalog's is a vpn app like any (its own site and certificate)"
      )
      (is
        (
          !(refused (
            lib.recursiveUpdate variants.sso {
              overrides.wireguardUsers.admin = baseVars.wireguardUsers.bob // {
                ip = "10.0.100.4";
              };
            }
          ))
        )
        "a VPN user may be named admin: Nextcloud's accounts from single sign-on are named by a hash (user_oidc's unique-uid), never an existing account"
      )
      (is
        (
          let
            # alice's two devices, one identity; bob as himself.
            shared = mkTestLab (
              lib.recursiveUpdate variants.sso {
                overrides.wireguardUsers = {
                  alice.ssoUser = "ally";
                  alice-phone = baseVars.wireguardUsers.bob // {
                    ip = "10.0.100.5";
                    ssoUser = "ally";
                  };
                };
              }
            );
            caddyfile = (object shared "wireguard" "ConfigMap" "wireguard-config").data.Caddyfile;
            block =
              name:
              lib.head (
                lib.splitString "}\n" (lib.elemAt (lib.splitString "handle @auth_${name} {" caddyfile) 1)
              );
          in
          renders shared
          && lib.hasInfix ''header_up X-Remote-User "ally"'' (block "alice")
          && lib.hasInfix ''header_up X-Remote-User-Email "ally@auth.yourdomain.example.com"'' (block "alice")
          && lib.hasInfix ''header_up X-Remote-User "ally"'' (block "alice_phone")
          && lib.hasInfix ''header_up X-Remote-User "bob"'' (block "bob")
          && lib.hasInfix ''header_up X-Remote-User-Email "bob@auth.yourdomain.example.com"'' (block "bob")
        )
        "ssoUser: the identity Caddy vouches for (default the VPN user's name); two devices sharing one render, both signing in as it"
      )
      (is (lib.elem "auth.yourdomain.example.com"
        (object labs.sso "wireguard" "Certificate" "sso-tls").spec.dnsNames
      ) "the proxy's certificate covers auth.<domain>")
      (is
        (
          lib.hasInfix "sso-nextcloud-client-secret" (secretsScript labs.sso)
          && lib.hasInfix "nextcloud/sso-nextcloud (nextcloud/sso-nextcloud): client-secret sso_nextcloud_client_secret" (
            secretsScript labs.sso
          )
          && !lib.hasInfix "nextcloud-sso-secret" (secretsScript labs.sso)
        )
        "the OIDC client secret is pushed (Nextcloud's through the generic path: sso-nextcloud), the header-SSO secret is gone"
      )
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
      podOf = l: app: (object l app "Deployment" app).spec.template.spec;
      pod = l: podOf l "forgejo";
      forgejoPod = pod lab;
      vaultwardenContainer = lib.head (podOf lab "vaultwarden").containers;
      vaultwardenEnv = lib.listToAttrs (
        map (e: lib.nameValuePair e.name (e.value or null)) vaultwardenContainer.env
      );
      # Nextcloud, as a NixOS image (variants.sso.overrides): the other
      # side of single sign-on, for what's specific to that fallback (its
      # CA bundle joined by an init container, and SSL_CERT_FILE for every
      # unit): Forgejo now has a real Kubernetes side (its own chart),
      # which reads the Secret itself (app.sso.secretName) rather than
      # through that mechanism.
      nextcloudPod = podOf lab "nextcloud";
      nextcloudContainer = lib.head nextcloudPod.containers;
      inherit (lab.nixidyEnv.config.nixlab.secrets) values;
      # The settings the catalog's images are built with (catalog.nix).
      settingsIn =
        o: name:
        (lib.findFirst (a: a.name == name) null
          (import ../../modules/apps/catalog.nix {
            inherit lib;
            userVars = typedVars (lib.recursiveUpdate baseVars o);
          }).kubernetesApps
        ).settings;
      settings = settingsIn overrides;
      inherit
        (import ../../lib {
          inherit lib;
          inherit (nixlabDeps) handover interfaces;
        })
        catalog
        oci
        ;
      c = catalog;
      # An app's NixOS image's system, as the nodes build it.
      system =
        name:
        (oci.system {
          inherit pkgs;
          nixos = c.imageNixosOf name (settings name);
        }).config;
      unit = name: u: (system name).systemd.services.${u};
      oneshot = unit "forgejo" "forgejo-sso";
      # (The entries' own settings, before the module system.)
      forgejoSettings = (c.entries.forgejo.native.nixos (settings "forgejo")).services.forgejo.settings;
      vaultwarden =
        (c.entries.vaultwarden.native.nixos (settings "vaultwarden")).services.vaultwarden.config;
      cloudflareOverrides = lib.recursiveUpdate overrides { cloudflare.enable = true; };
      cloudflareLab = mkTestLab { overrides = cloudflareOverrides; };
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
      (is
        (
          lib.any (v: v.name == "sso" && v.secret.secretName == "sso-forgejo") forgejoPod.volumes
          # Mounted on its own sidecar (the "ops" container, which sets up
          # the login source), not its main container (never reads it).
          && lib.any (
            c: lib.any (m: m.name == "sso" && m.mountPath == "/nixlab/sso") c.volumeMounts
          ) forgejoPod.containers
          &&
            (settings "forgejo").sso == {
              issuer = "https://auth.yourdomain.example.com";
              clientId = "forgejo";
              secretFile = "/nixlab/sso/client-secret";
              caFile = "/nixlab/ca/ca-bundle.crt";
              # Forgejo has a Kubernetes side of its own (its chart): it
              # also gets the Secret itself (docs/adding-charts.md).
              secretName = "sso-forgejo";
              secretKey = "client-secret";
            }
          && (settingsIn cloudflareOverrides "forgejo").sso.caFile == null
        )
        "the app gets the issuer, its client id, the secret as a file (and, for its chart, the Secret itself), and with the internal CA a bundle that trusts it"
      )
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
        && oci.problems "forgejo" (system "forgejo") == [ ]
      ) "Forgejo: a oneshot adds (or updates) the VPN login source, the secret from its credential")
      (is
        (
          (unit "forgejo" "forgejo").serviceConfig.Type == "notify"
          && lib.elem "forgejo.service" oneshot.after
          && lib.elem "forgejo.service" oneshot.requires
          && !(lib.hasInfix "/version" oneshot.script)
          && !(lib.hasInfix "exit 0" oneshot.script)
          && oneshot.serviceConfig.Restart == "on-failure"
        )
        "Forgejo: the login source's oneshot starts once Forgejo says it's ready (Type=notify), no polling, and fails (and retries) when it fails"
      )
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
          (c.entries.vaultwarden.native.nixos (settings "vaultwarden"))
          .systemd.services.vaultwarden.serviceConfig.LoadCredential
          == "client-secret:/nixlab/sso/client-secret"
      ) "Vaultwarden's NixOS form: its SSO settings, the secret from its credential")
      (is
        (
          vaultwardenEnv.SSO_ENABLED or null == "true"
          && vaultwardenEnv.SSO_AUTHORITY or null == "https://auth.yourdomain.example.com"
          && vaultwardenEnv.SSO_CLIENT_ID or null == "vaultwarden"
          && vaultwardenEnv.SSO_CLIENT_SECRET_FILE or null == "/nixlab/sso/client-secret"
          && !(vaultwardenEnv ? SSO_CLIENT_SECRET)
          && vaultwardenEnv.SSL_CERT_FILE or null == "/nixlab/ca/ca-bundle.crt"
          && lib.elem {
            name = "sso";
            mountPath = "/nixlab/sso";
            readOnly = true;
          } vaultwardenContainer.volumeMounts
          && lib.any (
            v: v.name == "sso" && v.secret.secretName == "sso-vaultwarden"
          ) (podOf lab "vaultwarden").volumes
        )
        "Vaultwarden on Kubernetes (its image): the same SSO settings, the client secret read from the Secret mounted as a file (never a value), Dex's CA trusted"
      )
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
          == "rewrite name exact auth.yourdomain.example.com ${
            net.serviceHost {
              name = "wireguard-proxy";
              namespace = "wireguard-system";
            }
          } answer auto"
          && object lab "wireguard" "Service" "wireguard-proxy" != null
          &&
            lib.elem "auth.yourdomain.example.com"
              (object lab "wireguard" "Certificate" "sso-tls").spec.dnsNames
        )
        "pods reach the issuer: auth.<domain> resolves to the VPN pod's Caddy in the cluster, with a certificate for it"
      )
      (is
        (
          lib.any (
            e: e.name == "SSL_CERT_FILE" && e.value == "/nixlab/ca/ca-bundle.crt"
          ) nextcloudContainer.env
          && lib.hasInfix "/sso-ca/ca.crt > /nixlab/ca/ca-bundle.crt" (
            lib.concatStringsSep " " (lib.head nextcloudPod.initContainers).command
          )
          && object lab "nextcloud" "Certificate" "sso-ca" != null
          && !((podOf cloudflareLab "nextcloud") ? initContainers)
          && (system "nextcloud").systemd.globalEnvironment.SSL_CERT_FILE == "/nixlab/ca/ca-bundle.crt"
          # Forgejo's own chart gets the same Certificate (for its sidecar
          # to trust Dex), but no CA-joining init container or
          # SSL_CERT_FILE of its own: it reads the Secret itself.
          && object lab "forgejo" "Certificate" "sso-ca" != null
        )
        "with the internal CA, a NixOS image trusts Dex's certificate (its CA joined to a CA bundle, for every unit); with Let's Encrypt, nothing to add"
      )
      (is (lib.hasInfix ''header_up X-Remote-User-Email "alice@auth.yourdomain.example.com"''
        (object lab "wireguard" "ConfigMap" "wireguard-config").data.Caddyfile
      ) "the email claim is a valid address (Forgejo and Vaultwarden make accounts from it)")
    ];

  # Catalog single sign-on refused where it can't work: secretEnv, a client
  # named like a catalog app, apps without SSO, natively.
  sso-apps-refused =
    let
      overrides = lib.recursiveUpdate variants.sso.overrides {
        apps = {
          forgejo.enable = true;
          vaultwarden.enable = true;
        };
      };
      refusedWith = changes: refused { overrides = lib.recursiveUpdate overrides changes; };
    in
    expect "sso-apps-refused" [
      (is (refusedWith {
        sso.clients = [
          {
            id = "grafana";
            redirectURIs = [ "https://g/" ];
            secretEnv = "X";
          }
        ];
      }) "sso.clients.<id>.secretEnv is refused (nixlab generates the secret)")
      (is (refusedWith {
        sso.clients = [
          {
            id = "forgejo";
            redirectURIs = [ "https://g/" ];
          }
        ];
      }) "a client named like a catalog app with SSO is refused")
      (is (refusedWith {
        apps.jellyfin = {
          enable = true;
          sso = true;
        };
      }) "apps.<name>.sso = true for an app without SSO is refused")
      (is (refusedWith {
        apps.forgejo.runtime = "native";
        apps.forgejo.sso = true;
      }) "apps.<name>.sso = true natively is refused (Kubernetes only)")
    ];

  # Catalog single sign-on, natively (PLAN 2g.A1): a provider with a native
  # deployment (Authelia, core/sso/'s capabilities.native) accepts a native
  # catalog app's OIDC client the same way Kubernetes does; one that
  # doesn't (Dex) refuses with an accurate message naming itself, never a
  # hardcoded "Dex" (the bug this fixes: modules/apps/catalog.nix's own
  # ssoErrorsOf used to blame Dex even with sso.provider = "authelia").
  sso-native-apps =
    let
      catalogOf =
        o:
        import ../../modules/apps/catalog.nix {
          inherit lib;
          userVars = typedVars (lib.recursiveUpdate baseVars o);
        };
      # A fully native lab (no Kubernetes): Authelia is the only provider
      # that can run there, so single sign-on works only with it.
      nativeAuthelia = {
        kubernetes.enable = false;
        # The internal CA (no public certificate): caFile is Caddy's own
        # native root certificate then (cloudflare.enable defaults to true,
        # template/vars.nix; the Kubernetes-side sso-apps test above turns
        # it off with Cloudflare on instead).
        cloudflare.enable = false;
        sso = {
          enable = true;
          provider = "authelia";
        };
        apps.forgejo = {
          enable = true;
          runtime = "native";
          sso = true;
        };
      };
      lab = catalogOf nativeAuthelia;
      forgejoSettings = l: l.settingsOf "forgejo" nativeAuthelia.apps.forgejo;
    in
    expect "sso-native-apps" [
      (is (lab.formErrors == [ ])
        "a native-capable provider (Authelia) accepts a native catalog app's SSO: ${toString lab.formErrors}"
      )
      (is
        (
          (forgejoSettings lab).sso == {
            issuer = "https://auth.yourdomain.example.com";
            clientId = "forgejo";
            secretFile = "/run/secrets/nixlab-forgejo-sso-client-secret";
            caFile = "/var/lib/caddy/.local/share/caddy/pki/authorities/local/root.crt";
          }
        )
        "its client secret is sops-nix's file (never the Nix store, never a Kubernetes Secret: it isn't on Kubernetes), its CA the native gateway's own"
      )
      (is
        (
          (forgejoSettings (catalogOf (lib.recursiveUpdate nativeAuthelia { cloudflare.enable = true; })))
          .sso.caFile == null
        )
        "with a public certificate (cloudflare.enable), nothing to add: the system's own bundle already trusts it"
      )
      (is (
        (catalogOf (lib.recursiveUpdate nativeAuthelia { sso.provider = "dex"; })).formErrors == [
          "apps.forgejo.sso: Dex has no native deployment (core/sso/'s capabilities.native): turn on kubernetes.enable, or set sso.provider to one that runs natively"
        ]
      ) "Dex can't run natively (unlike Authelia): the refusal names it, never a hardcoded provider")
      (is
        (
          (catalogOf {
            sso.enable = true;
            apps.forgejo = {
              enable = true;
              runtime = "native";
              sso = true;
            };
          }).formErrors == [
            # No sso.provider: sso.provider's default, Authelia (core/sso/
            # options.nix) - named dynamically (provider.title), never a
            # hardcoded "Dex" (the bug this test guards against, above).
            "apps.forgejo.sso: single sign-on is for apps on Kubernetes (Authelia is only reachable from the cluster): remove apps.forgejo.runtime = \"native\", or the setting"
          ]
        )
        "with Kubernetes on, the provider (Authelia, or Dex) only ever deploys there too: a native app still can't reach it"
      )
    ];
}
