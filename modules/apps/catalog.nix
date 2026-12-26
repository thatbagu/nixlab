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
  # What lib/ needs from modules/ (handover, interfaces): same top-level
  # directory here, so no cross-dir import (tests/unit/repo.nix
  # no-cross-imports). mk-nixlab.nix gives the lab's own render these
  # already computed; this file is also called directly (e.g. nix run
  # .#new's scaffold check), so it builds its own, same shape.
  core = import ../core { inherit lib; };
  names = import ../../lib/helpers/names.nix { inherit lib; };
  handover = import ./handover { inherit lib names; };
  interfaces = import ../interfaces.nix { inherit lib core; };
  nixlabArgs = {
    inherit
      lib
      extraCatalog
      core
      handover
      interfaces
      ;
  };
  nixlabLib = import ../../lib nixlabArgs;
  cat = nixlabLib.catalog;
  inherit (nixlabLib) oci;
  vars = userVars._nixlab.derived;
  catalog = cat.entries;
  kube = userVars.kubernetes.enable;
  first = (import ../../lib (nixlabArgs // { extraCatalog = null; })).nodes.firstMaster userVars;
  # Where a native app runs unless its settings say: the first master.
  defaultNode = if first == null then null else first.hostname;
  enabled = lib.filterAttrs (name: a: (a.enable or false) && catalog ? ${name}) userVars.apps;
  runtimeOf =
    name: a:
    cat.runtimeFor {
      can = cat.runtimesOf catalog.${name};
      asked = a.runtime or null;
      inherit kube;
    };
  # Single sign-on for an app (its entry's meta.sso): with sso.enable, for
  # the apps on Kubernetes, or natively when the selected provider can run
  # there too (core/sso/'s capabilities.native, Authelia's: without
  # Kubernetes the provider itself only ever runs natively - derived.core.
  # gateway.node, which native.nix's own `here` keys off, is null with
  # Kubernetes on, modules/vars/derived/platform.nix - so a native app
  # asking for SSO while the lab runs Kubernetes still has nothing to talk
  # to: ssoErrorsOf's own runtime check catches that), unless
  # apps.<name>.sso = false.
  nativeSsoOk = !kube && core.sso.providers.${vars.ssoProvider}.capabilities.native;
  ssoOn =
    name: a:
    vars.features.sso
    && (catalog.${name}.meta or { }) ? sso
    && (catalog.${name} ? native || catalog.${name} ? kubernetes)
    && (runtimeOf name a == "kubernetes" || (nativeSsoOk && runtimeOf name a == "native"))
    && lib.defaultTo cat.commonDefaults.sso (a.sso or null);
  # Where the app's client secret is mounted on Kubernetes (the Secret
  # sso-<name>), and with the internal CA, the CA bundle that trusts the
  # provider's certificate too.
  ssoDir = "/nixlab/sso";
  caDir = "/nixlab/ca";
  internalCa = !vars.cloudflare;
  # Natively: the same secrets/k8s/ file the cluster would use (sops, read
  # by sops-nix: modules/nixos/native/apps/secrets.nix, never the Nix
  # store), at the path cat.secrets.pathOf already derives for any other
  # catalog secret. The provider's own CA, when it's the lab's own (no
  # public certificate): Caddy's native gateway (core/gateway/native.nix)
  # makes one root certificate for every host it serves, including the
  # provider's (modules/core/gateway/caddy/default.nix's own comment; the
  # same path tests/vm/sso-authelia-native.nix checks for). Trusted for an
  # app on the gateway's own node (apps.<name>.node's default); on another
  # node, trust it yourself (docs/sso.md) or turn on cloudflare.enable for
  # a public certificate instead.
  nativeSsoSecretFile =
    name:
    cat.secrets.pathOf {
      app = name;
      runtime = "native";
      secret = "sso";
      key = "client-secret";
    };
  nativeCaCert = "/var/lib/caddy/.local/share/caddy/pki/authorities/local/root.crt";
  nodeAddresses = lib.unique (lib.catAttrs "address" (lib.attrValues userVars.nodes));

  # (Settings left null mean the default; the entry's own are typed, with
  # their defaults: cat.withSettings.)
  settingsOf =
    name: a:
    let
      rt = runtimeOf name a;
    in
    cat.withSettings name (
      {
        host = cat.commonDefaults.hostOf name userVars.domain;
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
          "fresh"
          "keepOldData"
        ]
      )
      # What the entry's NixOS module configures its OIDC login with: the
      # client secret is a file, for LoadCredential - on Kubernetes the
      # Secret mounted in its pod, natively sops-nix's copy on its node
      # (nativeSsoSecretFile).
      // lib.optionalAttrs (ssoOn name a) {
        sso = {
          inherit (vars.sso) issuer;
          clientId = name;
          secretFile = if rt == "kubernetes" then "${ssoDir}/client-secret" else nativeSsoSecretFile name;
          # With the internal CA: a CA bundle that trusts the provider's
          # certificate too, for an app that doesn't read SSL_CERT_FILE
          # (null: the system's bundle does).
          caFile =
            if !internalCa then
              null
            else if rt == "kubernetes" then
              "${caDir}/ca-bundle.crt"
            else
              nativeCaCert;
        }
        # Running on its Kubernetes side (a chart's values) may need the
        # Secret itself (not an opt-in one nobody asked for: cat.hasKube) -
        # never natively, even for an entry that has one (cat.hasKube looks
        # only at the entry, not at where this app runs).
        // lib.optionalAttrs (rt == "kubernetes" && cat.hasKube name a) {
          secretName = vars.sso.secretName name;
          secretKey = "client-secret";
        };
      }
      # Its own Secrets' files, where it runs (lib/catalog.nix secrets).
      // lib.optionalAttrs (cat.secrets.of name != { }) {
        secretFiles = cat.secrets.filesOf name rt;
      }
    );

  # Each app turned on, its settings (once per app: settingsOf types them).
  settings = lib.mapAttrs settingsOf enabled;
  kubernetesApps =
    lib.mapAttrsToList
      (name: _: {
        inherit name;
        kind = cat.kindOf name settings.${name};
        settings = settings.${name};
      })
      (lib.filterAttrs (name: a: runtimeOf name a == "kubernetes" && catalog.${name} ? native) enabled);

  # Its data between its runtimes (modules/apps/handover/app.nix): for an
  # entry that can run either way (its own image or chart on Kubernetes,
  # or its NixOS image when allowed) and can carry it (not move.enable =
  # false), unless apps.<name>.fresh. nixlab.app's arguments for it. With
  # Kubernetes off too: natively its takeover then says where its data
  # lives (the handover marker), so turning Kubernetes on later (growing
  # one machine into a cluster: docs/adding-nodes.md) hands the data over
  # instead of starting it empty there.
  bothSides =
    name: a:
    let
      e = catalog.${name};
      app = settings.${name} or (settingsOf name a);
      kind = cat.kindOf name app;
      can = cat.runtimesOf e;
    in
    e ? native
    && lib.elem "native" can
    && lib.elem "kubernetes" can
    && (
      lib.elem kind [
        "image"
        "chart"
      ]
      || (kind == "nixos-image" && (a.nixosImage or false))
    )
    && cat.nativePathsOf name app != { };
  # Whether an app's data can be carried by the switch it makes here
  # (lib/catalog.nix moveOf: native to its Kubernetes form, or back), and
  # why not: each switch is its own, as its handover overrides say.
  movable = name: app: (cat.moveOf name app).enable;
  whyNot =
    name: app:
    let
      m = cat.moveOf name app;
    in
    if m.reason != null then
      m.reason
    else
      "its handover overrides say so: move${
        lib.optionalString (
          (cat.handoverOf name app).move or { } ? ${cat.switchOf name app}
        ) ".\"${cat.switchOf name app}\""
      }.enable = false";
  handoverArgs =
    name: app:
    let
      a = enabled.${name};
      o = cat.handoverOf name app;
    in
    {
      fresh =
        !(bothSides name a)
        || lib.defaultTo cat.commonDefaults.fresh (a.fresh or null)
        || !(movable name app);
      keepOldData = lib.defaultTo cat.commonDefaults.keepOldData (a.keepOldData or null);
      # Its volumes, overrides applied (the rest of them: convert).
      volumes = cat.volumesOf name app;
      handover = removeAttrs o [
        "volumes"
        "claims"
        "move"
      ];
      handoverNode = if (app.node or null) != null then app.node else defaultNode;
      twoSided = true;
      kubeForm = cat.kindOf name app;
    };
  # A chart's claims: nixlab's <app>-<volume>, or a name the chart
  # generates (claims.<volume>.name), and the values path that takes each.
  chartClaimsOf =
    name: app:
    let
      o = (cat.handoverOf name app).claims or { };
    in
    lib.mapAttrs (
      v: _:
      let
        c =
          o.${v}
            or (throw "catalog entry ${name}: volumes.${v} needs claims.${v} in its handover overrides (catalog/handover/${name}.nix): the chart's value that takes nixlab's claim");
      in
      if builtins.isString c then
        {
          claim = nixlabLib.handover.claimOf name v;
          value = c;
        }
      else
        {
          claim = c.name;
          value = null;
        }
    ) (lib.filterAttrs (_: nixlabLib.handover.onKube) (cat.volumesOf name app));
  transport = vars.backups.apps.enable && vars.backups.appsRepository != null;

  inherit (cat) nixosOf imageNixosOf volumesOf;
  # The apps on Kubernetes as their NixOS images, by name (once for the lab):
  # the configuration each image boots and its tag, which the render's
  # Deployment (fallbackImage) and the nodes building it (mkNixlab) share.
  nixosImages = lib.listToAttrs (
    map (
      a:
      lib.nameValuePair a.name {
        # Where it's pinned (apps.<name>.node, a hostname: the Deployment's
        # nodeSelector), else null: the nodes that may run it load it.
        inherit (a.settings) node;
        nixos = imageNixosOf a.name a.settings;
        tag = cat.tagOf {
          inherit (a) name;
          inherit nixpkgs;
          # The login is the gateway's, not the image's.
          settings = removeAttrs a.settings [ "auth" ];
        };
      }
    ) (lib.filter (a: a.kind == "nixos-image") kubernetesApps)
  );

  # The app's module: natively its NixOS module (nixlab.app); on Kubernetes
  # its entry's Kubernetes side (appModule), else fallbackImage.
  appOf =
    helpers: name: app:
    let
      e = catalog.${name};
      sso = app ? sso;
    in
    {
      # Its own Secrets (its entry's `secrets`), on either runtime: made
      # and delivered with the platform's (platform/core/secrets.nix).
      nixlab.appSecrets = lib.mapAttrs' (
        secret: keys:
        lib.nameValuePair (cat.secrets.secretName name secret) {
          namespace = name;
          keys = cat.secrets.keysOf name secret keys;
        }
      ) (cat.secrets.of name);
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
  # Its own Secrets in its pod (an image's, or its NixOS image's): each
  # mounted at secrets.dir <secret>, where app.secretFiles says, root's
  # only (systemd's LoadCredential reads them).
  secretsPod =
    name:
    let
      own = lib.attrNames (cat.secrets.of name);
    in
    lib.optionalAttrs (own != [ ]) {
      extraVolumes = map (secret: {
        name = "secret-${secret}";
        secret = {
          secretName = cat.secrets.secretName name secret;
          defaultMode = 256; # 0400
        };
      }) own;
      extraMounts = map (secret: {
        name = "secret-${secret}";
        mountPath = cat.secrets.dir secret;
        readOnly = true;
      }) own;
    };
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
    // lib.optionalAttrs (app ? calls) { inherit (app) calls; }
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
  # Its volumes (`volumes`): an image mounts each at its Kubernetes path,
  # a chart gets nixlab's claims through its values (claims.<volume>);
  # backed up but those with backup = false. `handed`: the volumes whose
  # claims the runtime switch makes (modules/apps/handover/app.nix).
  kubernetesArgs =
    name: app:
    kubernetesArgsWith {
      inherit name app;
      handed = [ ];
    };
  kubernetesArgsWith =
    {
      name,
      app,
      handed,
    }:
    let
      e = catalog.${name};
      k = e.kubernetes app;
      values = app.kubernetes or { };
      kind = cat.kindOf name app;
      vols = cat.volumesOf name app;
    in
    {
      inherit kind;
      # A chart with no bundled database it's allowed to run (nixlab's own
      # render refuses a Bitnami image): nixlab.database for it, next to
      # the chart (docs/catalog-entries.md).
      database = if kind == "chart" then (k.database or null) else null;
      args =
        if kind == "chart" then
          {
            inherit (k) chart;
            values = lib.recursiveUpdate (k.values or { }) values;
            service = k.service or name;
            port = k.port or 80;
            volumes = lib.mapAttrs (
              v: c:
              c
              // {
                inherit (vols.${v}) size backup;
                create = !(lib.elem v handed);
              }
            ) (chartClaimsOf name app);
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
              // k
            ) values)
            (ssoPod name app)
            (secretsPod name)
          ]
          // contractOf name app
          // {
            node = app.node or null;
            volumes = lib.mapAttrs (v: x: {
              inherit (x) size backup;
              path = x.kubernetes;
              subPath = x.subPath.kubernetes;
              create = !(lib.elem v handed);
            }) (lib.filterAttrs (_: nixlabLib.handover.onKube) vols);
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
      or (throw "catalog: no chart ${c} in pins/default.nix: pin it there (charts.\"${c}\" = { repo; version; }), then run `nix run .#fix` (docs/adding-charts.md)")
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
      kind = cat.kindOf name app;
      # Its data's takeover on Kubernetes (its claims and Job:
      # modules/k8s/handover.nix), for an image or a chart.
      ho = handoverArgs name app;
      plain = kubernetesArgs name app;
      # A chart's own database (nixlab.database, its `database`): while
      # the app runs natively with its data carried (not fresh), it's kept
      # at rest on Kubernetes (its claim only, no pod: serve = false), and
      # the retire Job's hooks mount that claim (retireClaims: its data
      # directory as $DATABASE_DATA), so the switch back can take its
      # content (the app's hooks: a dump). Going to Kubernetes, it's
      # served again, and the takeover's hooks load into it
      # (hooks.envFrom: its Secret).
      db = if kind == "chart" then (e.kubernetes app).database or null else null;
      keepDb = db != null && kube && transport && !ho.fresh;
      retireClaims = lib.optionals keepDb [
        {
          claim = nixlab.database.layout.claimOf db.name;
          var = "DATABASE_DATA";
          sub = nixlab.database.layout.pgdataIn;
        }
      ];
      entry = nixlab.appHandover.entryOf {
        inherit name;
        inherit (ho) fresh keepOldData volumes;
        convert = ho.handover.convert or null;
        hooks = ho.handover.hooks or null;
        kubeForm = kind;
        runtime = "kubernetes";
        node = ho.handoverNode;
        nixos = nixosOf name app;
        claims = lib.mapAttrs (_: c: c.claim) (
          lib.optionalAttrs (kind == "chart") (chartClaimsOf name app)
        );
        kubeOwner =
          if (plain.args.runAsUser or null) != null then
            "${toString plain.args.runAsUser}:${toString plain.args.runAsUser}"
          else
            "";
        kubeNode = app.node or null;
      };
      k = kubernetesArgsWith {
        inherit name app;
        handed = if entry == null then [ ] else map (p: p.volume) entry.paths;
      };
      handovers = lib.optionalAttrs (entry != null) { ${name} = entry; };
    in
    if app.runtime != "native" && kind == "image" then
      {
        imports = [ (nixlab.webApp k.args) ];
        nixlab.handovers = handovers;
      }
    else if app.runtime != "native" && kind == "chart" then
      {
        imports = [
          (nixlab.chartApp (k.args // { chart = chartOf helm charts k.args.chart; }))
        ]
        ++ lib.optional (k.database != null) (nixlab.database k.database);
        nixlab.handovers = handovers;
        nixlab.healthchecks = lib.optionalAttrs (e.meta.health or null != null) {
          ${name} = e.meta.health;
        };
        nixlab.appSecrets = lib.mapAttrs (_: keys: {
          namespace = name;
          inherit keys;
        }) k.secrets;
      }
    else
      {
        imports = [
          (nixlab.app (
            contractOf name app
            // {
              inherit (app) node runtime;
              inherit (e.native) port;
            }
            // handoverArgs name app
            // lib.optionalAttrs (retireClaims != [ ]) { inherit retireClaims; }
            // lib.optionalAttrs (e.meta.health or null != null) { healthcheck = e.meta.health; }
            # A login page in front (vars.nix auth): the gateway's, on either
            # runtime.
            // lib.optionalAttrs (app.auth or false) { auth = true; }
            // (
              if app.runtime == "native" then
                {
                  nixos = nixosOf name app;
                  # Its main unit, when its module has none named like it
                  # (native.unit: lib/native-state.nix unitOf).
                  unit = e.native.unit or null;
                  # More units to gate behind its takeover, when the
                  # derivation can't find them itself (native.handoverUnits:
                  # lib/native-state.nix handoverUnitsOf).
                  handoverUnits = e.native.handoverUnits or [ ];
                  # Its own Secrets' keys, for its node's sops-nix, and (with
                  # single sign-on) its OIDC client secret, the same way
                  # (nativeSsoSecretFile's own name): never the Nix store.
                  secretFiles =
                    lib.concatMapAttrs (
                      secret: keys:
                      lib.mapAttrs' (
                        key: _:
                        lib.nameValuePair (cat.secrets.sopsName name secret key) {
                          secret = cat.secrets.secretName name secret;
                          inherit key;
                        }
                      ) keys
                    ) (cat.secrets.of name)
                    // lib.optionalAttrs (app ? sso) {
                      ${cat.secrets.sopsName name "sso" "client-secret"} = {
                        secret = vars.sso.secretName name;
                        key = "client-secret";
                      };
                    };
                }
              else
                # Its NixOS module too (as the native branch above gives it):
                # nixlab.handovers.<name>.nixos was always null for a NixOS
                # image (only the native branch set it), so the retire step
                # (modules/nixos/native/apps, retirees/retireeServices) could
                # never find its real dynamic state directories when its data
                # was still on a node it left for Kubernetes, and fell back to
                # a guessed path. With two such apps retiring from the same
                # node at once this reached code that isn't null-safe (a NixOS
                # option expecting a string got this entry's null
                # `secretFiles`, a coercion error) - not reached with only one.
                fallbackImage name app // { nixos = nixosOf name app; }
            )
          ))
        ]
        # (Natively, its chart's database at rest, for the switch back: db
        # above.)
        ++ lib.optional keepDb (nixlab.database (db // { serve = false; }));
      };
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
        image = "${cat.repository name}:${nixosImages.${name}.tag}";
        labels."nixlab.dev/kind" = "nixos-image";
        pod = {
          runtimeClassName = oci.runtimeClass;
          terminationGracePeriodSeconds = 60;
          # Its own user namespace (Kubernetes user namespaces, beta and on
          # by default since 1.33): CAP_SYS_ADMIN below then only ever
          # applies inside it, mapped to an unprivileged range on the node,
          # never the node's own root (lib/catalog/oci.nix).
          hostUsers = false;
        };
        container = {
          tty = true;
          # Built on the nodes, in no registry: until a node has switched to
          # the configuration that builds it, the pod says so
          # (ErrImageNeverPull), not "repository does not exist".
          imagePullPolicy = "Never";
          # A unit with a non-root User= (nixpkgs' own hardening presets:
          # most of them) and any one of several common hardening settings
          # together (ProtectHostname, RestrictNamespaces, PrivateDevices,
          # ...: systemd's own context_has_seccomp) makes systemd try to
          # *keep* CAP_SYS_ADMIN and CAP_SETPCAP across the UID change, to
          # re-apply its seccomp filter once it's dropped root (exec-invoke.c);
          # without them (nothing here adds any capability back yet: oci.nix's
          # own refused list and its PrivateUsers override both still assume
          # none are needed) the unit never starts ("Failed to keep
          # CAP_SYS_ADMIN", exit 217/USER) - found testing Immich's NixOS
          # image, the first nixosImage entry any test has ever put through a
          # runtime switch. CAP_SETPCAP is already in the pod's default set;
          # CAP_SYS_ADMIN isn't - given back only inside the pod's own user
          # namespace (hostUsers above), not the node's.
          securityContext.capabilities.add = [ "SYS_ADMIN" ];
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
      (secretsPod name)
    ];
  # apps.<name>.sso = true where single sign-on can't be: not enabled (or
  # enabled with a provider that has nowhere to run), or this app's own
  # runtime can't reach it (the lab runs Kubernetes and the provider is
  # there, but this app is forced native). The provider named here is
  # always the selected one (core.sso.providers.${vars.ssoProvider}), never
  # a literal: with sso.provider = "authelia" the same messages name
  # Authelia, not Dex.
  ssoErrorsOf =
    name: a:
    let
      e = catalog.${name};
      asked = lib.defaultTo false (a.sso or null);
      provider = core.sso.providers.${vars.ssoProvider};
      rt = runtimeOf name a;
      runtimeOk = rt == "kubernetes" || (nativeSsoOk && rt == "native");
    in
    lib.optional (asked && !((e.meta or { }) ? sso))
      "apps.${name}.sso: ${name} has no single sign-on in the catalog (the SSO column): remove the setting"
    ++ lib.optional (
      asked && (e.meta or { }) ? sso && !userVars.sso.enable
    ) "apps.${name}.sso: needs sso.enable = true: turn it on, or remove the setting"
    ++
      lib.optional (asked && (e.meta or { }) ? sso && userVars.sso.enable && !vars.features.sso)
        "apps.${name}.sso: ${provider.title} has no native deployment (core/sso/'s capabilities.native): turn on kubernetes.enable, or set sso.provider to one that runs natively"
    ++
      lib.optional (asked && (e.meta or { }) ? sso && vars.features.sso && !runtimeOk)
        "apps.${name}.sso: single sign-on is for apps on Kubernetes (${provider.title} is only reachable from the cluster): remove apps.${name}.runtime = \"native\", or the setting"
    ++
      lib.optional (ssoOn name a && lib.elem name (map (c: c.id or null) vars.sso.clients))
        "sso.clients: \"${name}\" is the catalog app ${name}'s own client: pick another id (or set apps.${name}.sso = false)";
  # An entry that can't carry its data between runtimes (move.enable =
  # false) asked to run on the side it doesn't by default: the build can't
  # know it ran elsewhere before, so it's refused unless you say it starts
  # afresh there.
  moveErrorsOf =
    name: a:
    let
      e = catalog.${name};
      default = cat.runtimeFor {
        can = cat.runtimesOf e;
        inherit kube;
      };
    in
    lib.optional
      (
        !(movable name (settingsOf name a))
        && (a.runtime or null) != null
        && a.runtime != default
        && !(lib.defaultTo false (a.fresh or null))
      )
      "apps.${name}.runtime = \"${a.runtime}\": ${name}'s data can't be carried by its switch ${cat.switchOf name (settingsOf name a)} (${whyNot name (settingsOf name a)}). If it starts afresh there, set apps.${name}.fresh = true (its data on the other side stays where it is)";
  # The same, for an entry whose Kubernetes side is opt-in (kubernetesSide,
  # e.g. Nextcloud's chart): asking for it is also a deviation from the
  # default (its NixOS image) that may have data under it already, and
  # moveErrorsOf above doesn't see it (the runtime itself doesn't change).
  kubernetesSideErrorsOf =
    name: a:
    let
      resolved = settingsOf name a;
    in
    lib.optional
      (
        (a.kubernetesSide or null) != null
        && cat.hasKube name resolved
        && !(movable name resolved)
        && !(lib.defaultTo false (a.fresh or null))
      )
      "apps.${name}.kubernetesSide = \"${resolved.kubernetesSide}\": ${name}'s data can't be carried by its switch ${cat.switchOf name resolved} (${whyNot name resolved}). If it starts afresh there, set apps.${name}.fresh = true (its data on the NixOS image stays where it is)";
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
            "calls"
          ]
      );
      # Its Kubernetes side of its own (chart or image): the platform's part
      # isn't its to set. (Not an opt-in one nobody asked for: cat.hasKube;
      # its settings resolved, not raw: an opted-out entry's own kubernetes
      # function is never called with a's gaps unfilled.)
      resolved = settingsOf name a;
      kind = cat.kindOf name resolved;
      side = rt == "kubernetes" && cat.hasKube name resolved;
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
        "calls"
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
              ]) " (from the entry's volumes)"
            }: ${
              if
                lib.elem k [
                  "host"
                  "exposure"
                  "vpnGroups"
                  "auth"
                  "node"
                  "allowFrom"
                  "calls"
                  "isolation"
                ]
              then
                "use apps.${name}.${k}"
              else
                "remove it"
            }"
          ) (lib.filter (k: values ? ${k}) contract)
        )
        ++
          lib.optional (side && kind == "chart" && (a.auth or false))
            "apps.${name}.auth: not for an app from a Helm chart yet (the login is nixlab.webApp's): remove it, or reach the app over the VPN only (exposure = \"vpn\")"
        ++
          lib.optional (side && kind == "chart" && (a.node or null) != null)
            "apps.${name}.node: an app from a Helm chart is pinned through its values: remove it, and set the chart's nodeSelector in apps.${name}.kubernetes";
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
        "apps.${name}.native: ${name} has no NixOS form to apply it to (it runs only on Kubernetes): remove the setting"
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
    volumesOf
    ;
  # For the tests (the parity harness, tests/parity.nix): an app's settings
  # as its entry's sides get them, and its Kubernetes side's arguments.
  inherit settingsOf kubernetesArgs;
  # The apps on Kubernetes that have a NixOS form, and what their Kubernetes
  # side is; those that run as NixOS images, which go on the nodes
  # (mkNixlab).
  inherit kubernetesApps nixosImages;
  # How each app's data goes between its runtimes: its volumes (each one's
  # path on either side, subPath, owner, exclude), a chart's claims, its
  # conversion, or that it can't (move.enable = false, and why).
  handover = lib.mapAttrs (
    name: _:
    let
      e = catalog.${name};
      app = settings.${name};
      o = cat.handoverOf name app;
    in
    {
      kind = cat.kindOf name app;
      volumes = cat.volumesOf name app;
      claims = lib.optionalAttrs (cat.kindOf name app == "chart") (
        lib.mapAttrs (_: c: c.claim) (chartClaimsOf name app)
      );
      convert = if o ? convert then { inherit (o.convert) volumes; } else null;
      # Going back to its database dump (nixlab restore <app> --db).
      dbRestore = e.meta.dbRestore or null;
      move = {
        enable = movable name app;
        reason = if movable name app then null else (cat.moveOf name app).reason;
      };
    }
  ) (lib.filterAttrs (name: _: !(catalog.${name} ? module)) enabled);
  # Names in vars.nix apps that the catalog doesn't have. (A setting an
  # entry doesn't have is refused by its typed options: modules/vars.)
  unknown = lib.filter (n: !(catalog ? ${n})) (lib.attrNames userVars.apps);
  # Overrides for the side an app doesn't run on: kept (a runtime switch
  # takes them), but they don't apply. nixosImage for an entry with a
  # Kubernetes side of its own: ignored (that side is used).
  warnings = lib.concatLists (
    lib.mapAttrsToList (
      name: a:
      let
        e = catalog.${name};
        rt = runtimeOf name a;
        side = rt == "kubernetes" && cat.hasKube name settings.${name};
      in
      lib.optional ((a.native or { }) != { } && side)
        "apps.${name}.native is set, but ${name} runs on Kubernetes (its ${
          cat.kindOf name settings.${name}
        }): it won't apply (apps.${name}.kubernetes does)"
      ++
        lib.optional ((a.kubernetes or { }) != { } && !side && !(e ? module))
          "apps.${name}.kubernetes is set, but ${name} ${
            if rt == "native" then
              "runs natively: it won't apply (apps.${name}.native does)"
            else
              "has no Kubernetes side of its own (it runs as a NixOS image): it won't apply (apps.${name}.native does)"
          }"
      ++
        # Switching its runtime wouldn't carry its data: nothing to carry it.
        # (Without Kubernetes, nothing switches it: nixlab grow refuses
        # instead, tools/nodes/grow.nix.)
        lib.optional
          (
            kube
            && bothSides name a
            && !transport
            && movable name settings.${name}
            && !(lib.defaultTo false (a.fresh or null))
          )
          "apps.${name} can run on Kubernetes or natively, but switching its runtime won't carry its data: turn on per-app backups to S3 (backups.apps), or set apps.${name}.fresh = true to say each side starts with what it has"
      ++
        lib.optional ((a.nixosImage or false) && (!(e ? native) || cat.hasKube name settings.${name}))
          "apps.${name}.nixosImage is set, but ${name} ${
            if cat.hasKube name settings.${name} then
              "has a Kubernetes deployment of its own (its ${cat.kindOf name settings.${name}}), which it uses"
            else
              "has no NixOS form"
          }: it's ignored (remove it)"
    ) enabled
  );
  # Apps turned on in a form their entry doesn't have, or that can't run here.
  formErrors = lib.concatLists (
    lib.mapAttrsToList (
      name: a:
      cat.volumeErrors name
      ++ cat.versionErrors name
      ++ cat.metaErrors name
      ++ cat.importErrors name
      ++ formErrorsOf name a
      ++ ssoErrorsOf name a
      ++ moveErrorsOf name a
      ++ kubernetesSideErrorsOf name a
    ) enabled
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
      kind = cat.kindOf name settings.${name};
      label = cat.kindLabels.${cat.kindOf name settings.${name}};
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
