# The catalog's apps turned on in vars.nix (apps.<name>.enable), as nixidy
# app modules. Imported by nixidy.nix (a list known before the module system
# runs: userVars is a special argument).
#
# An entry (catalog/<name>.nix, or yours: extraCatalog) is data: meta, its
# typed settings, and the app as `native` (its NixOS module), `kubernetes`
# (its real Kubernetes deployment: an image through nixlab.webApp, or a Helm
# chart through nixlab.chartApp, with the platform's part applied here), or
# `module` (a nixidy module the platform routes, on Kubernetes only). An
# entry without a `kubernetes` side runs on Kubernetes only if you allow its
# NixOS image (apps.<name>.nixosImage: its NixOS configuration booted under
# systemd in a pod, lib/oci.nix); otherwise asking for Kubernetes is an
# error. Where it runs: apps.<name>.runtime, by default "kubernetes" when the
# lab runs k3s (kubernetes.enable), else "native" (so in a lab with k3s, such
# an entry needs one of the two settings).
{
  lib,
  userVars,
  nixpkgs ? "",
  extraCatalog ? null,
}:

let
  nixlabLib = import ../../lib { inherit lib extraCatalog; };
  cat = nixlabLib.catalog;
  inherit (nixlabLib) oci;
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
    && (catalog.${name}.meta or { }) ? sso
    && (catalog.${name} ? native || catalog.${name} ? kubernetes)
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

  # (Settings left null mean the default; the entry's own are typed, with
  # their defaults: cat.withSettings.)
  settingsOf =
    name: a:
    let
      rt = runtimeOf name a;
    in
    cat.withSettings name (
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
          "nixosImage"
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
        }
        # A Kubernetes side (a chart's values) may need the Secret itself.
        // lib.optionalAttrs (catalog.${name} ? kubernetes) {
          secretName = vars.sso.secretName name;
          secretKey = "client-secret";
        };
      }
    );

  # Each app turned on, its settings (once per app: settingsOf types them).
  settings = lib.mapAttrs settingsOf enabled;
  kubernetesApps =
    lib.mapAttrsToList
      (name: _: {
        inherit name;
        kind = cat.kinds.${name};
        settings = settings.${name};
      })
      (lib.filterAttrs (name: a: runtimeOf name a == "kubernetes" && catalog.${name} ? native) enabled);

  inherit (cat) nixosOf imageNixosOf stateOf;
  tagOf =
    name: app:
    cat.tagOf {
      inherit name nixpkgs;
      # The login is the gateway's, not the image's.
      settings = removeAttrs app [ "auth" ];
    };

  # The app's module: natively its NixOS module (nixlab.app); on Kubernetes
  # its entry's Kubernetes side (appModule), else fallbackImage.
  appOf =
    helpers: name: app:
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
      imports = [ (appModule helpers name app) ];
    };
  # Single sign-on on Kubernetes: the client secret (sso-<name>) mounted
  # where settings.sso.secretFile says; with the internal CA, Dex's
  # certificate is trusted through SSL_CERT_FILE: the image's CA bundle
  # plus the internal CA (from a certificate of the same issuer), joined at
  # start by an init container (in alpine's image: its bundle and a shell).
  # (A NixOS image's units get it from its configuration: imageNixosOf.)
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
            image = bundleImage;
            command = [
              "/bin/sh"
              "-c"
              "cat /etc/ssl/certs/ca-certificates.crt /sso-ca/ca.crt > ${caDir}/ca-bundle.crt"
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
        extraResources = ssoCa name app;
      }
    );
  # With the internal CA: a certificate of the same issuer as Dex's, for its
  # CA (the Secret sso-ca, key ca.crt).
  ssoCa =
    name: app:
    lib.optional (app ? sso && internalCa) {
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
    };
  # (The same pin as platform/vpn/wireguard.nix's.)
  bundleImage = nixlabLib.images.alpine;

  # The platform's part of an app on Kubernetes, which an entry's
  # Kubernetes side doesn't repeat: where it's reached and by whom, its
  # login, its health path.
  contractOf =
    name: app:
    let
      e = catalog.${name};
    in
    {
      inherit name;
      inherit (app) host;
      # Who can reach it: apps.<name>.exposure, else the entry's default
      # (else the helper's, webApp's or nixlab.app's: lan, or public under
      # edge.domains).
      exposure = app.exposure or e.meta.exposure or null;
      vpnGroups = app.vpnGroups or null;
    }
    # Who else may connect to it (lib/apps/isolation.nix), when set.
    // lib.optionalAttrs (app ? allowFrom) { inherit (app) allowFrom; }
    // lib.optionalAttrs (app ? isolation) { inherit (app) isolation; };
  # webApp arguments merged: lists joined, attrsets merged, else the last.
  mergeArgs = builtins.zipAttrsWith (
    _: vs:
    if lib.all builtins.isList vs then
      lib.concatLists vs
    else if lib.all builtins.isAttrs vs then
      lib.foldl' lib.recursiveUpdate { } vs
    else
      lib.last vs
  );
  # An entry's Kubernetes side with the platform's part applied: the
  # arguments of nixlab.webApp (an image) or nixlab.chartApp (a chart), and
  # apps.<name>.kubernetes over the entry's (Helm values, or webApp
  # arguments).
  # An image's volumes are its native state at the paths stateMap gives
  # (`state` in its side says them instead), backed up but for noBackup.
  kubernetesArgs =
    name: app:
    let
      e = catalog.${name};
      k = e.kubernetes app;
      values = app.kubernetes or { };
      kind = cat.kinds.${name};
      stateMap = cat.stateMapOf name app;
      state =
        k.state or (lib.mapAttrs' (p: size: lib.nameValuePair stateMap.${p} size) (stateOf name app));
    in
    {
      inherit kind;
      args =
        if kind == "chart" then
          {
            inherit (k) chart;
            values = lib.recursiveUpdate (k.values or { }) values;
            service = k.service or name;
            port = k.port or 80;
            backupClaims = k.backupClaims or [ ];
            extraResources = (k.extraResources or [ ]) ++ ssoCa name app;
          }
          // contractOf name app
        else
          # Yours over the entry's (lists replaced), then single sign-on's
          # volumes, mounts, init container and certificate added to them:
          # a list of yours doesn't drop the platform's.
          mergeArgs [
            (lib.recursiveUpdate (
              {
                port = e.native.port or 80;
              }
              // removeAttrs k [
                "state"
                "noBackup"
              ]
            ) values)
            (ssoPod name app)
          ]
          // contractOf name app
          // {
            node = app.node or null;
            storage = state;
            storageNoBackup = k.noBackup or (map (p: stateMap.${p} or p) (e.native.noBackup or [ ]));
            healthcheck = e.meta.health or null;
            auth = app.auth or false;
          };
      secrets = k.secrets or { };
    };
  # A chart pinned in charts/ ("<repo>/<chart>": nixlab's or yours), or one
  # given as its pin ({ repo; chart; version; chartHash; }).
  chartOf =
    helm: charts: c:
    if builtins.isString c then
      let
        parts = lib.splitString "/" c;
      in
      charts.${lib.head parts}.${lib.last parts}
      or (throw "catalog: no chart ${c} in charts/ (pin it: docs/adding-charts.md)")
    else if c ? chartHash then
      helm.downloadHelmChart c
    else
      c;
  appModule =
    {
      nixlab,
      charts,
      helm,
    }:
    name: app:
    let
      e = catalog.${name};
      kind = cat.kinds.${name};
      k = kubernetesArgs name app;
    in
    if app.runtime != "native" && kind == "image" then
      nixlab.webApp k.args
    else if app.runtime != "native" && kind == "chart" then
      {
        imports = [ (nixlab.chartApp (k.args // { chart = chartOf helm charts k.args.chart; })) ];
        nixlab.healthchecks = lib.optionalAttrs (e.meta.health or null != null) {
          ${name} = e.meta.health;
        };
        nixlab.appSecrets = lib.mapAttrs (_: keys: {
          namespace = name;
          inherit keys;
        }) k.secrets;
      }
    else
      nixlab.app (
        contractOf name app
        // {
          inherit (app) node runtime;
          inherit (e.native) port;
          state = stateOf name app;
          noBackup = e.native.noBackup or [ ];
        }
        // lib.optionalAttrs (e.meta.health or null != null) { healthcheck = e.meta.health; }
        # A login page in front (vars.nix auth; Kubernetes only: nixlab.app
        # refuses it for native apps).
        // lib.optionalAttrs (app.auth or false) { auth = true; }
        // (if app.runtime == "native" then { nixos = nixosOf name app; } else fallbackImage name app)
      );
  # An entry without a Kubernetes side of its own, on Kubernetes (allowed:
  # apps.<name>.nixosImage): its NixOS image (lib/oci.nix, built on the
  # nodes: mkNixlab), with its data at the same paths, as nixlab.app
  # arguments. systemd is PID 1: the runtime that gives it a writable
  # cgroup, a terminal for its console (the journal: kubectl logs), /run
  # and /tmp of its own, time to stop its units, and the app's health path
  # checked, so the pod restarts when the app is down (systemd itself would
  # keep running). (The one place the fallback is chosen.)
  fallbackImage =
    name: app:
    let
      health = catalog.${name}.meta.health or null;
      probe = {
        httpGet = {
          path = health;
          port = "http";
          httpHeaders = [
            {
              name = "Host";
              value = app.host;
            }
          ];
        };
        timeoutSeconds = 5;
      };
    in
    mergeArgs [
      {
        image = "${cat.repository name}:${tagOf name app}";
        labels."nixlab.dev/kind" = "nixos-image";
        pod = {
          runtimeClassName = oci.runtimeClass;
          terminationGracePeriodSeconds = 60;
        };
        container = {
          tty = true;
          # Built on the nodes, in no registry: until a node has switched to
          # the configuration that builds it, the pod says so
          # (ErrImageNeverPull), not "repository does not exist".
          imagePullPolicy = "Never";
        }
        // lib.optionalAttrs (health != null) {
          # Its first start (a setup, a migration) may take minutes.
          startupProbe = probe // {
            periodSeconds = 10;
            failureThreshold = 60;
          };
          livenessProbe = probe // {
            periodSeconds = 30;
            failureThreshold = 3;
          };
        };
        # A whole system: the app and what it brings (a database, a web
        # server) under systemd.
        resources = {
          requests = {
            cpu = "100m";
            memory = "256Mi";
          };
          limits.memory = "2Gi";
        };
        extraVolumes = [
          {
            name = "run";
            emptyDir.medium = "Memory";
          }
          {
            name = "tmp";
            emptyDir = { };
          }
        ];
        extraMounts = [
          {
            name = "run";
            mountPath = "/run";
          }
          {
            name = "tmp";
            mountPath = "/tmp";
          }
        ];
      }
      (ssoPod name app)
    ];
  # apps.<name>.sso = true where single sign-on can't be.
  ssoErrorsOf =
    name: a:
    let
      e = catalog.${name};
      asked = lib.defaultTo false (a.sso or null);
    in
    lib.optional (asked && !((e.meta or { }) ? sso))
      "apps.${name}.sso: ${name} has no single sign-on in the catalog (the SSO column): remove the setting"
    ++ lib.optional (
      asked && (e.meta or { }) ? sso && !vars.features.sso
    ) "apps.${name}.sso: needs sso.enable = true (and Kubernetes)"
    ++
      lib.optional
        (asked && (e.meta or { }) ? sso && vars.features.sso && runtimeOf name a != "kubernetes")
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
            "allowFrom"
          ]
      );
      # Its Kubernetes side of its own (chart or image): the platform's part
      # isn't its to set.
      kind = cat.kinds.${name};
      side = rt == "kubernetes" && catalog.${name} ? kubernetes;
      values = a.kubernetes or { };
      contract = [
        "name"
        "namespace"
        "host"
        "exposure"
        "vpnGroups"
        "auth"
        "node"
        "healthcheck"
        "storage"
        "storageNoBackup"
        "allowFrom"
        "isolation"
      ];
      sideErrors =
        lib.optionals (side && kind == "image") (
          map (
            k:
            "apps.${name}.kubernetes.${k}: the platform sets it${
              lib.optionalString (lib.elem k [
                "storage"
                "storageNoBackup"
              ]) " (from the entry's native state and stateMap)"
            }: ${
              if
                lib.elem k [
                  "host"
                  "exposure"
                  "vpnGroups"
                  "auth"
                  "node"
                  "allowFrom"
                  "isolation"
                ]
              then
                "use apps.${name}.${k}"
              else
                "remove it"
            }"
          ) (lib.filter (k: values ? ${k}) contract)
        )
        ++ lib.optional (
          side && kind == "chart" && (a.auth or false)
        ) "apps.${name}.auth: not for an app from a Helm chart yet (the login is nixlab.webApp's)"
        ++
          lib.optional (side && kind == "chart" && (a.node or null) != null)
            "apps.${name}.node: an app from a Helm chart is pinned through its values (apps.${name}.kubernetes: the chart's nodeSelector)";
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
    # (Explicit: a NixOS image is the fallback, never chosen for you.)
    else if rt == "kubernetes" && kind == "nixos-image" && !(a.nixosImage or false) then
      [
        "apps.${name} has no Kubernetes deployment of its own (no chart or image). Run it natively (apps.${name}.runtime = \"native\"), or allow a NixOS image on Kubernetes: apps.${name}.nixosImage = true."
      ]
    else if (a.native or { }) != { } && !(catalog.${name} ? native) then
      [
        "apps.${name}.native: ${name} has no NixOS form to apply it to (it runs only on Kubernetes)"
      ]
    else if (a.kubernetes or { }) != { } && catalog.${name} ? module then
      [
        "apps.${name}.kubernetes: ${name} is placed and routed by the platform (no Kubernetes side of its own to apply it to): remove the setting"
      ]
    else if sideErrors != [ ] then
      sideErrors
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
        reach = contractOf name (
          {
            host = "${name}.${userVars.domain}";
          }
          // lib.filterAttrs (_: v: v != null) a
        );
        level = vars.exposure.of reach.host reach.exposure;
      in
      # (The entry's own default too: Vaultwarden's "vpn" needs the VPN.)
      vars.exposure.errors "apps.${name}${
        lib.optionalString ((a.exposure or null) == null) " (the catalog's default exposure)"
      }" level
      ++ vars.exposure.vpnGroupErrors "apps.${name}" level reach.vpnGroups;
in
{
  inherit
    catalog
    defaultNode
    nixosOf
    imageNixosOf
    stateOf
    tagOf
    ;
  # For the tests (the parity harness, tests/parity.nix): an app's settings
  # as its entry's sides get them, and its Kubernetes side's arguments.
  inherit settingsOf kubernetesArgs;
  # The apps on Kubernetes that have a NixOS form, and what their Kubernetes
  # side is: the NixOS images go on the nodes (mkNixlab).
  inherit kubernetesApps;
  # How each app's data goes between its runtimes: where each native state
  # path is on Kubernetes (stateMap), its own steps for data that differs
  # (migrate), or that it can't (move.enable = false, and why).
  handover = lib.mapAttrs (
    name: _:
    let
      e = catalog.${name};
    in
    {
      kind = cat.kinds.${name};
      stateMap = cat.stateMapOf name settings.${name};
      migrate = e.migrate or null;
      move = {
        enable = e.move.enable or true;
        reason = e.move.reason or null;
      };
    }
  ) (lib.filterAttrs (name: _: !(catalog.${name} ? module)) enabled);
  # Names in vars.nix apps that the catalog doesn't have. (A setting an
  # entry doesn't have is refused by its typed options: modules/vars.)
  unknown = lib.filter (n: !(catalog ? ${n})) (lib.attrNames (userVars.apps or { }));
  # Overrides for the side an app doesn't run on: kept (a runtime switch
  # takes them), but they don't apply. nixosImage for an entry with a
  # Kubernetes side of its own: ignored (that side is used).
  warnings = lib.concatLists (
    lib.mapAttrsToList (
      name: a:
      let
        e = catalog.${name};
        rt = runtimeOf name a;
        side = rt == "kubernetes" && e ? kubernetes;
      in
      lib.optional ((a.native or { }) != { } && side)
        "apps.${name}.native is set, but ${name} runs on Kubernetes (its ${cat.kinds.${name}}): it won't apply (apps.${name}.kubernetes does)"
      ++
        lib.optional ((a.kubernetes or { }) != { } && !side && !(e ? module))
          "apps.${name}.kubernetes is set, but ${name} ${
            if rt == "native" then
              "runs natively: it won't apply (apps.${name}.native does)"
            else
              "has no Kubernetes side of its own (it runs as a NixOS image): it won't apply (apps.${name}.native does)"
          }"
      ++
        lib.optional ((a.nixosImage or false) && !(e ? native && !(e ? kubernetes)))
          "apps.${name}.nixosImage is set, but ${name} ${
            if e ? kubernetes then
              "has a Kubernetes deployment of its own (its ${cat.kinds.${name}}), which it uses"
            else
              "has no NixOS form"
          }: it's ignored (remove it)"
    ) enabled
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
      # On Kubernetes: its chart, its image, or its NixOS image; and as shown.
      kind = cat.kinds.${name};
      label = cat.kindLabels.${cat.kinds.${name}};
      fallback = kube && rt == "native" && !(lib.elem "kubernetes" (cat.runtimesOf catalog.${name}));
    }
  ) enabled;
  # An entry with a module (Kubernetes-only apps the platform routes) is that
  # module, given the app's settings as `app`; the rest go through appOf.
  # With a NixOS image, the RuntimeClass its pods run with (the runtime is
  # on every Kubernetes node: modules/nixos/cluster/k3s.nix).
  modules =
    lib.optional (lib.any (a: a.kind == "nixos-image") kubernetesApps) {
      applications.nixos-images = {
        namespace = "kube-system";
        syncWave = 1;
        yamls = [ (builtins.toJSON oci.runtimeClassObject) ];
      };
    }
    ++ lib.mapAttrsToList (
      name: _:
      let
        e = catalog.${name};
      in
      if e ? module then
        lib.setFunctionArgs (args: e.module (args // { app = settings.${name}; })) (
          removeAttrs (lib.functionArgs e.module) [ "app" ]
        )
      else
        {
          nixlab,
          charts,
          lib,
          ...
        }:
        appOf {
          inherit nixlab charts;
          inherit (lib) helm;
        } name settings.${name}
    ) enabled;
}
