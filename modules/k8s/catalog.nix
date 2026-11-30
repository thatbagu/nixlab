# The catalog's apps turned on in vars.nix (apps.<name>.enable), as nixidy
# app modules. Imported by nixidy.nix (a list known before the module system
# runs: userVars is a special argument).
#
# An entry (catalog/<name>.nix) is data: meta, and the app as `native` (its
# NixOS module: natively, or on Kubernetes as an image built from it,
# lib/oci.nix), or as `module` (a nixidy module the platform routes, on
# Kubernetes only). Where it runs: apps.<name>.runtime, by default
# "kubernetes" when the lab runs k3s (kubernetes.enable), else "native".
{
  lib,
  userVars,
  nixpkgs ? "",
}:

let
  cat = (import ../../lib { inherit lib; }).catalog;
  vars = import ../vars/derive.nix userVars;
  catalog = cat.entries;
  kube = userVars.kubernetes.enable or true;
  first = (import ../../lib { inherit lib; }).nodes.firstMaster userVars;
  # Where a native app runs unless its settings say: the first master.
  defaultNode = if first == null then null else first.hostname;
  enabled = lib.filterAttrs (name: a: (a.enable or false) && catalog ? ${name}) (
    userVars.apps or { }
  );
  runtimeOf =
    name: a:
    cat.runtimeFor {
      can = cat.runtimesOf catalog.${name};
      asked = a.runtime or null;
      inherit kube;
    };
  # Single sign-on for an app (its entry's meta.sso): with sso.enable, for
  # the apps on Kubernetes (Dex is only reachable from the cluster), unless
  # apps.<name>.sso = false.
  ssoOn =
    name: a:
    vars.features.sso
    && catalog.${name}.meta ? sso
    && catalog.${name} ? native
    && runtimeOf name a == "kubernetes"
    && lib.defaultTo true (a.sso or null);
  # Where the app's client secret is mounted (the Secret sso-<name>), and
  # with the internal CA, the CA bundle that trusts Dex's certificate too.
  ssoDir = "/nixlab/sso";
  caDir = "/nixlab/ca";
  internalCa = !vars.cloudflare;
  nodeAddresses = lib.unique (
    lib.filter (x: x != null) (map (n: n.address or null) (lib.attrValues (userVars.nodes or { })))
  );

  # (Settings left null mean the default.)
  settingsOf =
    name: a:
    let
      rt = runtimeOf name a;
    in
    {
      host = "${name}.${userVars.domain}";
      # On Kubernetes the scheduler places it, unless you pin it.
      node = if rt == "native" then defaultNode else null;
      runtime = rt;
      # Where its requests come from: the gateway or the VPN's Caddy (on
      # Kubernetes, pods; natively, this node or another), for an app that
      # takes the client's address from X-Forwarded-For from them only.
      proxies =
        if rt == "native" then
          [
            "127.0.0.1"
            "::1"
            vars.gateway.podCidr
          ]
          ++ nodeAddresses
        else
          [ vars.gateway.podCidr ];
    }
    // lib.filterAttrs (_: v: v != null) (
      removeAttrs a [
        "enable"
        "runtime"
        "sso"
      ]
    )
    # What the entry's NixOS module configures its OIDC login with: the
    # client secret is a file, for LoadCredential.
    // lib.optionalAttrs (ssoOn name a) {
      sso = {
        inherit (vars.sso) issuer;
        clientId = name;
        secretFile = "${ssoDir}/client-secret";
        # With the internal CA: a CA bundle that trusts Dex's certificate
        # too, for an app that doesn't read SSL_CERT_FILE (null: the
        # system's bundle does).
        caFile = if internalCa then "${caDir}/ca-bundle.crt" else null;
      };
    };

  inherit (cat) nixosOf stateOf;
  tagOf =
    name: app:
    cat.tagOf {
      inherit name nixpkgs;
      # The login is the gateway's, not the image's.
      settings = removeAttrs app [ "auth" ];
    };

  # The nixlab.app call for an app: natively its NixOS module; on Kubernetes
  # that module's service as an image (lib/oci.nix, built on the nodes),
  # with its data at the same paths.
  appOf =
    nixlab: name: app:
    let
      e = catalog.${name};
      sso = app ? sso;
    in
    {
      # Its OIDC client: Dex sends the browser back to the app's host.
      nixlab.sso.clients = lib.optionalAttrs sso {
        ${name} = {
          name = e.meta.sso.name or name;
          namespace = name;
          redirectURIs = map (p: "https://${app.host}${p}") e.meta.sso.redirectPaths;
        };
      };
      imports = [ (appModule nixlab name app) ];
    };
  # Single sign-on on Kubernetes: the client secret (sso-<name>) mounted
  # where settings.sso.secretFile says; with the internal CA, Dex's
  # certificate is trusted through SSL_CERT_FILE: the image's CA bundle
  # plus the internal CA (from a certificate of the same issuer), joined at
  # start by an init container.
  ssoPod =
    name: app:
    lib.optionalAttrs (app ? sso) (
      {
        extraVolumes = [
          {
            name = "sso";
            secret.secretName = vars.sso.secretName name;
          }
        ]
        ++ lib.optionals internalCa [
          {
            name = "sso-ca";
            secret = {
              secretName = "sso-ca";
              items = [
                {
                  key = "ca.crt";
                  path = "ca.crt";
                }
              ];
            };
          }
          {
            name = "ca-bundle";
            emptyDir = { };
          }
        ];
        extraMounts = [
          {
            name = "sso";
            mountPath = ssoDir;
            readOnly = true;
          }
        ]
        ++ lib.optional internalCa {
          name = "ca-bundle";
          mountPath = caDir;
          readOnly = true;
        };
      }
      // lib.optionalAttrs internalCa {
        env.SSL_CERT_FILE = "${caDir}/ca-bundle.crt";
        initContainers = [
          {
            name = "ca-bundle";
            image = "${cat.repository name}:${tagOf name app}";
            command = [
              "/bin/bash"
              "-c"
              "cat /etc/ssl/certs/ca-bundle.crt /sso-ca/ca.crt > ${caDir}/ca-bundle.crt"
            ];
            securityContext.allowPrivilegeEscalation = false;
            volumeMounts = [
              {
                name = "sso-ca";
                mountPath = "/sso-ca";
                readOnly = true;
              }
              {
                name = "ca-bundle";
                mountPath = caDir;
              }
            ];
          }
        ];
        extraResources = [
          {
            apiVersion = "cert-manager.io/v1";
            kind = "Certificate";
            metadata = {
              name = "sso-ca";
              namespace = name;
            };
            spec = {
              secretName = "sso-ca";
              dnsNames = [ app.host ];
              issuerRef = {
                name = vars.tls.defaultIssuer;
                kind = "ClusterIssuer";
              };
            };
          }
        ];
      }
    );
  appModule =
    nixlab: name: app:
    let
      e = catalog.${name};
    in
    nixlab.app (
      {
        inherit name;
        inherit (app) host node runtime;
        inherit (e.native) port;
        state = stateOf name app;
        noBackup = e.native.noBackup or [ ];
        healthcheck = e.meta.health;
        # Who can reach it: apps.<name>.exposure, else the entry's default
        # (else nixlab.app's: lan, or public under edge.domains).
        exposure = app.exposure or e.meta.exposure or null;
        vpnGroups = app.vpnGroups or null;
      }
      # A login page in front (vars.nix auth; Kubernetes only: nixlab.app
      # refuses it for native apps).
      // lib.optionalAttrs (app.auth or false) { auth = true; }
      // (
        if app.runtime == "native" then
          { nixos = nixosOf name app; }
        else
          { image = "${cat.repository name}:${tagOf name app}"; } // ssoPod name app
      )
    );
  # apps.<name>.sso = true where single sign-on can't be.
  ssoErrorsOf =
    name: a:
    let
      e = catalog.${name};
      asked = lib.defaultTo false (a.sso or null);
    in
    lib.optional (asked && !(e.meta ? sso))
      "apps.${name}.sso: ${name} has no single sign-on in the catalog (the SSO column): remove the setting"
    ++ lib.optional (
      asked && e.meta ? sso && !vars.features.sso
    ) "apps.${name}.sso: needs sso.enable = true (and Kubernetes)"
    ++
      lib.optional (asked && e.meta ? sso && vars.features.sso && runtimeOf name a != "kubernetes")
        "apps.${name}.sso: single sign-on is for apps on Kubernetes (Dex is only reachable from the cluster): remove runtime = \"native\", or the setting"
    ++
      lib.optional (ssoOn name a && lib.elem name (map (c: c.id or null) vars.sso.clients))
        "sso.clients: \"${name}\" is the catalog app ${name}'s own client: pick another id (or set apps.${name}.sso = false)";
  formErrorsOf =
    name: a:
    let
      rt = runtimeOf name a;
      can = cat.runtimesOf catalog.${name};
      # An entry with a module: the platform places and routes it (the
      # edge proxy, at its fixed name), so the settings appOf reads would
      # be silently ignored.
      fixed = lib.optionals (catalog.${name} ? module) (
        lib.filter
          (
            k:
            !(lib.elem (a.${k} or null) [
              null
              false
            ])
          )
          [
            "host"
            "node"
            "auth"
          ]
      );
    in
    if
      !(lib.elem rt [
        "native"
        "kubernetes"
      ])
    then
      [ "apps.${name}.runtime is \"native\" or \"kubernetes\", not \"${rt}\"" ]
    else if !(lib.elem rt can) then
      [
        "apps.${name}: ${name} runs only ${lib.concatStringsSep " or " can}${
          lib.optionalString (rt == "kubernetes") " (it can't be a pod)"
        }: ${
          if (a.runtime or null) != null then
            "remove apps.${name}.runtime"
          else
            "it needs kubernetes.enable = true"
        }"
      ]
    else if rt == "kubernetes" && !kube then
      [
        "apps.${name}${
          lib.optionalString ((a.runtime or null) == null) " (Kubernetes only)"
        }: needs kubernetes.enable = true"
      ]
    else if (a.nixos or { }) != { } && !(catalog.${name} ? native) then
      [
        "apps.${name}.nixos: ${name} has no NixOS form to apply it to (it runs only on Kubernetes)"
      ]
    else if fixed != [ ] then
      map (
        k:
        "apps.${name}.${k}: ${name} is placed and routed by the platform (the edge proxy, at its fixed name), not as an app: remove the setting"
      ) fixed
    else if catalog.${name} ? module then
      map
        (
          k:
          "apps.${name}.${k}: ${name} is public by nature (the edge proxy routes it, not as an app): remove the setting"
        )
        (
          lib.filter (k: (a.${k} or null) != null) [
            "exposure"
            "vpnGroups"
          ]
        )
    else
      let
        level = vars.exposure.of (a.host or "${name}.${userVars.domain}") (
          a.exposure or catalog.${name}.meta.exposure or null
        );
      in
      # (The entry's own default too: Vaultwarden's "vpn" needs the VPN.)
      vars.exposure.errors "apps.${name}${
        lib.optionalString ((a.exposure or null) == null) " (the catalog's default exposure)"
      }" level
      ++ vars.exposure.vpnGroupErrors "apps.${name}" level (a.vpnGroups or null);
in
{
  inherit
    catalog
    defaultNode
    nixosOf
    stateOf
    tagOf
    ;
  # The apps that run on Kubernetes: their images go on the nodes (mkNixlab).
  kubernetesApps =
    lib.mapAttrsToList
      (name: a: {
        inherit name;
        settings = settingsOf name a;
      })
      (lib.filterAttrs (name: a: runtimeOf name a == "kubernetes" && catalog.${name} ? native) enabled);
  # Names in vars.nix apps that the catalog doesn't have.
  unknown = lib.filter (n: !(catalog ? ${n})) (lib.attrNames (userVars.apps or { }));
  # Settings neither apps.<name> (options.nix) nor the app's entry
  # (meta.settings) has: most likely a typo, which would otherwise be
  # silently ignored (apps.vaultwarden.singups).
  unknownSettings =
    let
      # (Not the module system's own: _module, _freeformOptions.)
      typed = lib.filter (n: !lib.hasPrefix "_" n) (
        lib.attrNames (
          (lib.evalModules { modules = [ ../vars/options.nix ]; }).options.apps.type.getSubOptions [ ]
        )
      );
    in
    lib.concatLists (
      lib.mapAttrsToList (
        name: a:
        let
          known = typed ++ lib.attrNames (catalog.${name}.meta.settings or { });
        in
        map (k: "apps.${name}.${k}: unknown setting (known: ${lib.concatStringsSep ", " known})") (
          lib.subtractLists known (lib.attrNames a)
        )
      ) (lib.filterAttrs (n: _: catalog ? ${n}) (userVars.apps or { }))
    );
  # Apps turned on in a form their entry doesn't have, or that can't run here.
  formErrors = lib.concatLists (
    lib.mapAttrsToList (name: a: formErrorsOf name a ++ ssoErrorsOf name a) enabled
  );
  # Each enabled app and where it runs, for `nixlab status`: a native app in
  # a lab with k3s has no failover.
  placement = lib.mapAttrs (
    name: a:
    let
      rt = runtimeOf name a;
    in
    {
      runtime = rt;
      fallback = kube && rt == "native" && !(lib.elem "kubernetes" (cat.runtimesOf catalog.${name}));
    }
  ) enabled;
  # An entry with a module (Kubernetes-only apps the platform routes) is that
  # module, given the app's settings as `app`; the rest go through appOf.
  modules = lib.mapAttrsToList (
    name: a:
    let
      e = catalog.${name};
    in
    if e ? module then
      lib.setFunctionArgs (args: e.module (args // { app = settingsOf name a; })) (
        removeAttrs (lib.functionArgs e.module) [ "app" ]
      )
    else
      { nixlab, ... }: appOf nixlab name (settingsOf name a)
  ) enabled;
}
