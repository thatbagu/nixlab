# The app catalog's machinery (the apps are data: catalog/<name>.nix, and
# yours: mkFlake's extraCatalog): where an app can and will run, its typed
# settings, its NixOS module (the catalog's settings with yours over them),
# and its image's name and tag on Kubernetes for an entry without a
# Kubernetes side of its own, when you allow it (a NixOS image: that module
# booted under systemd, oci.nix, built on each node; the render computes the
# same tag from the same inputs, so there's no registry).
{
  lib,
  oci,
  priorities,
  # The runtime switch's names and helpers (modules/apps/handover), and the
  # pinned images (a conversion's).
  handover,
  images,
  # Your entries (mkFlake's extraCatalog): a directory of <name>.nix, or an
  # attrset of entries; each wins over nixlab's of the same name.
  extraCatalog ? null,
  # What `nix run .#fix` computed for the entries whose native package
  # follows their image (version.follows = "image"): pins/lock.json's
  # native.<app> (lock, its .NET dependencies among them at
  # lock.<app>.nuget.<source>), nixlab's and yours (lib/pins.nix).
  native ? {
    lock = { };
  },
  # The pinned icons (pins/default.nix icons, lib/pins.nix), by name: an
  # entry's meta.icon, when it has one, names one of these. Read-only data
  # (url, hash): fetching one is the catalog-site output's job, not this
  # file's (so loading the catalog never needs the network).
  icons ? { },
}:

let
  todo = import ./todo.nix { inherit lib; };
  importLib = import ./import.nix { inherit lib; };
in
rec {
  inherit (oci) repository;

  # Entries from a directory (each <name>.nix, or <name>/default.nix; names
  # starting with "_" are skipped, like apps/), or an attrset of entries
  # (each a set, a file, or a function, as nixlab's: called with what it
  # asks for of { lib, images }, so `{ lib }:` and `{ lib, images, ... }:`
  # both work).
  load =
    src:
    let
      fromDir = lib.mapAttrs' (n: t: lib.nameValuePair (lib.removeSuffix ".nix" n) (src + "/${n}")) (
        lib.filterAttrs (
          n: t:
          !lib.hasPrefix "_" n
          && n != "default.nix"
          && (
            (t == "regular" && lib.hasSuffix ".nix" n)
            || (t == "directory" && builtins.pathExists (src + "/${n}/default.nix"))
          )
        ) (builtins.readDir src)
      );
      raw = if builtins.isAttrs src && !(src ? outPath) then src else fromDir;
      isFile = e: builtins.isPath e || builtins.isString e;
      entry =
        e:
        let
          v = if isFile e then import e else e;
        in
        if lib.isFunction v then v (callArgs (lib.functionArgs v)) else v;
      given = { inherit lib images; };
      # (A function without a { ... } pattern gets them all.)
      callArgs = wanted: if wanted == { } then given else builtins.intersectAttrs wanted given;
      # An entry `nix run .#new` wrote is refused until it's filled in
      # (lib/todo.nix): each `# TODO(new):` line left, and each meta field
      # still its placeholder ("TODO..."), named.
      filledIn =
        n: e: v:
        let
          placeholders = map (k: "meta.${k}") (
            lib.filter (k: lib.hasPrefix "TODO" (toString (v.meta.${k} or ""))) [
              "category"
              "description"
              "homepage"
              "health"
            ]
          );
          fields = lib.optionals (isFile e) (todo.fieldsIn e) ++ placeholders;
          shown =
            if isFile src then
              "${baseNameOf (toString src)}/${baseNameOf (toString e)}"
            else if isFile e then
              toString e
            else
              n;
        in
        if fields == [ ] then
          v
        else
          throw (
            todo.message {
              inherit shown fields;
              doc = "docs/catalog-entries.md";
            }
          );
    in
    if src == null then
      { }
    else
      lib.mapAttrs (n: e: {
        value = filledIn n e (entry e);
        # Where it's written, when it's a file or a directory of its own
        # (the image's tag hashes it: tagOf).
        source = if builtins.isPath e || builtins.isString e then e else null;
      }) raw;

  # nixlab's entries (catalog/), then yours over them.
  nixlab = load ../../catalog;
  # Yours (extraCatalog): meta.tier defaults to "standard" when you don't
  # give one (nixlab's own entries always say it themselves: metaErrors
  # requires it). Promoting one is a maintainer's call (docs/catalog-
  # entries.md, "Catalog tiers"), not something `extraCatalog` opts into by
  # itself.
  ours = lib.mapAttrs (
    _: e: e // { value = lib.recursiveUpdate { meta.tier = "standard"; } e.value; }
  ) (load extraCatalog);
  loaded = nixlab // ours;
  withDocs =
    n: e:
    lib.recursiveUpdate e {
      meta = (e.meta or { }) // {
        docs = docsOf n;
      };
    };
  nixlabEntries = lib.mapAttrs (n: e: withDocs n e.value) nixlab;
  # The entries, by name, each with its sibling catalog/docs/<name>.nix (or
  # extraCatalog's) merged into meta.docs.
  entries = lib.mapAttrs (n: e: withDocs n e.value) loaded;
  # Each entry's source: its file, or its directory with everything in it
  # (yours); null for an entry given inline (an attrset).
  sources = lib.mapAttrs (_: e: e.source) loaded;

  # An app's settings with its entry's own typed (its `settings`, module
  # options: nixlab's features for it, the same on both sides, e.g. Forgejo's
  # mirrors) and their defaults filled in: what its native and Kubernetes
  # sides get as `app`. (vars.nix types them already; this also covers the
  # tools and tests, which read vars.nix as it is.)
  withSettings =
    name: app:
    let
      opts = entries.${name}.settings or { };
      own = lib.filterAttrs (n: v: opts ? ${n} && v != null) app;
    in
    # (An app that has them all already went through here: settingsOf's.)
    if lib.all (n: (app.${n} or null) != null) (lib.attrNames opts) then
      app
    else
      app
      //
        removeAttrs
          (lib.evalModules {
            prefix = [
              "apps"
              name
            ];
            modules = [
              { options = opts; }
              {
                _file = "vars.nix";
                config = own;
              }
            ];
          }).config
          [ "_module" ];

  # Whether an app uses its entry's real Kubernetes side (a chart or an
  # image), given its settings. Always, unless the entry opts that side in
  # (meta.kubernetesOptIn = true, for an entry with a NixOS form too: a
  # chart or image not proven enough yet to be the default): then only
  # once the app asks for it (apps.<name>.kubernetesSide = "chart"), so a
  # NixOS image stays its default and fallback until it does
  # (docs/catalog-entries.md).
  hasKube =
    name: app:
    (entries.${name} ? kubernetes)
    && (
      !(entries.${name}.meta.kubernetesOptIn or false) || (app.kubernetesSide or "nixosImage") == "chart"
    );

  # An app's actual Kubernetes-side kind, given its settings: "chart" (its
  # Helm chart, through nixlab.chartApp), "image" (its image, through
  # nixlab.webApp), "nixos-image" (none it uses: its NixOS configuration as
  # an image, oci.nix, when you allow it, apps.<name>.nixosImage) or
  # "module" (a nixidy module the platform routes).
  kindOf =
    name: app:
    if hasKube name app then
      if (entries.${name}.kubernetes app) ? chart then "chart" else "image"
    else if entries.${name} ? native then
      "nixos-image"
    else
      "module";

  # The same, with no lab's settings (the catalog page, and everywhere an
  # app's own apps.<name>.kubernetesSide doesn't apply): an opt-in entry's
  # default kind. (Once per entry.)
  kinds = lib.mapAttrs (
    name: _:
    kindOf name (
      withSettings name {
        host = "${name}.example.org";
        node = null;
        runtime = "kubernetes";
        proxies = [ ];
      }
    )
  ) entries;

  # How an entry can run: meta.runtimes when it says, else from its form (a
  # NixOS module: natively; on Kubernetes, its own side, else as a NixOS
  # image, which you allow per app). The tests check every entry claiming
  # "kubernetes" works.
  runtimesOf =
    e:
    e.meta.runtimes
      or (lib.optional (e ? native) "native" ++ lib.optional (e ? native || e ? kubernetes) "kubernetes");

  # The runtime an app gets: the one asked for (apps.<name>.runtime), else
  # Kubernetes when the lab runs k3s and the app can, else natively when it
  # can (a native-only app runs natively next to k3s).
  runtimeFor =
    {
      can,
      asked ? null,
      kube,
    }:
    if asked != null then
      asked
    else if kube && lib.elem "kubernetes" can then
      "kubernetes"
    else if lib.elem "native" can then
      "native"
    else
      "kubernetes";

  # What apps.<name>'s settings become when null (lib/apps/common-defaults.nix,
  # also read by modules/apps/catalog.nix and lib/apps/isolation.nix, so they
  # can never disagree), plus node, whose resolution needs runtimesOf above:
  # the first master, for an app that only ever runs natively (no
  # "kubernetes" in runtimesOf, so its runtime is always "native", whatever
  # kubernetes.enable and apps.<name>.runtime say); left to the scheduler
  # otherwise (Kubernetes places it, or you pin it). Read by
  # catalog/_apps-page.nix for its pages' "Settings every app has".
  commonDefaults = (import ../apps/common-defaults.nix) // {
    nodeOf = e: firstMaster: if lib.elem "kubernetes" (runtimesOf e) then null else firstMaster;
  };

  # An app's NixOS module: the catalog's settings, yours (apps.<name>.native)
  # over them: natively, and on Kubernetes in its NixOS image.
  # native.extra (optional): a NixOS module of the app's own (e.g. a helper
  # unit needing pkgs or config), imported as it is: only the settings in
  # native.nixos are the catalog's defaults under yours.
  nixosOf =
    name: app:
    let
      # (Its secrets' files where it runs, when the settings don't say
      # already: modules/apps/catalog.nix's do.)
      a =
        withSettings name app
        // lib.optionalAttrs (!(app ? secretFiles) && secrets.of name != { }) {
          secretFiles = secrets.filesOf name (app.runtime or "native");
        }
        # (With a version: its package at the version it follows,
        # app.nativePackage pkgs.)
        // lib.optionalAttrs (versionOf name != null) {
          nativePackage = pkgs: nativePackageOf name pkgs;
        };
    in
    {
      imports = [
        (priorities.deepDefault (entries.${name}.native.nixos a))
        ((entries.${name}.native.extra or (_: { })) a)
        (app.native or { })
      ];
    };

  # Its NixOS image's configuration (oci.nix adds what booting in a pod
  # needs): its NixOS module, and with single sign-on through the internal
  # CA, the bundle trusting Dex's certificate for every unit (a unit doesn't
  # get the container's environment, which has SSL_CERT_FILE too).
  imageNixosOf =
    name: app:
    let
      caFile = app.sso.caFile or null;
    in
    {
      imports = [ (nixosOf name app) ];
      systemd.globalEnvironment = lib.optionalAttrs (caFile != null) {
        SSL_CERT_FILE = caFile;
        NIX_SSL_CERT_FILE = caFile;
      };
    };

  # What each kind is called where it's shown (the catalog page, nixlab
  # status and routes).
  kindLabels = {
    chart = "chart";
    image = "image";
    nixos-image = "NixOS image";
    module = "module";
  };

  # Its volumes (`volumes`, or a function of the app's settings: a size it
  # lets you change), each with its overrides' (handoverOf) merged in and
  # the defaults filled in (modules/apps/handover volumesOf): { <volume> =
  # { name; size; native; kubernetes; backup; subPath; owner; exclude; }; }.
  volumesOf =
    name: app:
    let
      v = entries.${name}.volumes or { };
    in
    handover.volumesOf {
      volumes = if lib.isFunction v then v (withSettings name app) else v;
      overrides = (handoverOf name app).volumes or { };
    };
  # Its paths natively and their sizes (what a NixOS form keeps).
  nativePathsOf =
    name: app:
    lib.listToAttrs (
      map (v: lib.nameValuePair v.native v.size) (
        lib.filter (v: v.native != null) (lib.attrValues (volumesOf name app))
      )
    );

  # What an app's data needs that the defaults don't give, in one place:
  # nixlab's catalog/handover/<name>.nix (only for apps needing something
  # special; yours: handover/<name>.nix next to your entries, or the entry's
  # own `handover`), apps.<name>.handover (vars.nix) over it:
  #   claims.<volume>   a chart's: the values path that takes nixlab's claim
  #                     ("persistence.existingClaim"), or { name = "<claim>"; }
  #                     for the name a StatefulSet's volumeClaimTemplates
  #                     generate (nixlab makes that claim)
  #   volumes.<volume>  subPath, owner, exclude (volumesOf)
  #   convert           handover.sqlite { ... }, handover.postgres { ... } or
  #                     your own (modules/apps/handover convertOf), with
  #                     toKubernetes/toNative for one direction's own
  #   hooks             retire.before/after, takeover.before/after: shell
  #                     run at those points of a switch (modules/apps/
  #                     handover script; packages, image, envFrom)
  #   move              { enable = false; reason = "<why>"; }: its data can't
  #                     be carried between runtimes; move."<from>-><to>" =
  #                     { ... }: by that switch (moveOf)
  # A file is an attrset, or a function of { lib, handover } (handover: the
  # helpers).
  overrideFiles =
    sub: dir:
    let
      d = if dir == null || (builtins.isAttrs dir && !(dir ? outPath)) then null else dir + "/${sub}";
    in
    if d == null || !builtins.pathExists d then
      { }
    else
      lib.mapAttrs' (n: _: lib.nameValuePair (lib.removeSuffix ".nix" n) (d + "/${n}")) (
        lib.filterAttrs (n: t: t == "regular" && lib.hasSuffix ".nix" n && !lib.hasPrefix "_" n) (
          builtins.readDir d
        )
      );
  handoverFiles = overrideFiles "handover" ../../catalog // overrideFiles "handover" extraCatalog;

  # Each entry's own docs, in a file of their own next to it (never in the
  # entry itself: it's hashed into its NixOS image's tag), merged into
  # meta.docs: intro, notes, firstSteps, upgrade, data (docs/catalog-entries.md,
  # "Docs for your entry"). Yours (extraCatalog's) win, like your entries'.
  docsFiles = overrideFiles "docs" ../../catalog // overrideFiles "docs" extraCatalog;
  docsOf =
    name:
    let
      f = docsFiles.${name} or null;
      v = if f == null then { } else import f;
    in
    if lib.isFunction v then v { inherit lib; } else v;
  loadOverride =
    o:
    let
      v = if builtins.isPath o || builtins.isString o then import o else o;
    in
    if lib.isFunction v then
      v {
        inherit lib;
        handover = handover.helpers images;
      }
    else
      v;
  handoverOf =
    name: app:
    lib.foldl' lib.recursiveUpdate { } [
      (loadOverride (handoverFiles.${name} or { }))
      (loadOverride (entries.${name}.handover or { }))
      (app.handover or { })
    ];

  # The switch an app makes with these settings ("<from>-><to>": the
  # handover's pairOf, its form on Kubernetes being its kind), and whether it carries its data ({ enable; reason; }: the
  # handover's moveFor; an entry the platform deploys has none).
  switchOf = name: app: handover.pairOf (app.runtime or "kubernetes") (kindOf name app);
  moveOf =
    name: app:
    if kindOf name app == "module" then
      {
        enable = true;
        reason = null;
      }
    else
      handover.moveFor (handoverOf name app) (switchOf name app);
  # The switches an entry can make: native and back to each Kubernetes
  # form it has (its image or chart, and its NixOS image).
  pairsOfEntry =
    name: app:
    let
      e = entries.${name};
    in
    handover.pairsOf (
      lib.optional (e ? kubernetes) (
        if (e.kubernetes app) ? chart then handover.forms.chart else handover.forms.image
      )
      ++ lib.optional (e ? native) handover.forms.nixosImage
    );

  # Each entry's data, as the docs show it ("Data and switching": the
  # catalog page, catalog/_page.nix), with its default settings and no lab:
  # { <app> = { volumes.<v> = { size; native; kubernetes; backup; subPath;
  # owner; exclude; }; claims; convert (its volumes, or null); twoSided
  # (it runs both natively and on Kubernetes); movable; reason; }; }.
  dataAndSwitching = lib.mapAttrs (
    name: e:
    let
      app = withSettings name {
        host = "${name}.example.org";
        node = null;
        runtime = "kubernetes";
        proxies = [ ];
      };
      o = handoverOf name app;
    in
    {
      volumes = lib.mapAttrs (_: v: removeAttrs v [ "name" ]) (volumesOf name app);
      claims = lib.mapAttrs (_: c: if builtins.isString c then { value = c; } else c) (o.claims or { });
      convert = if o ? convert then { inherit (o.convert) volumes; } else null;
      twoSided = e ? native && lib.elem "kubernetes" (runtimesOf e);
      # Its default switch (to Kubernetes, its default form there).
      movable = (moveOf name app).enable;
      reason = if (moveOf name app).enable then null else (moveOf name app).reason;
    }
  ) (lib.filterAttrs (_: e: e ? volumes) entries);

  # What's wrong with an entry's volumes: one with both sides (a NixOS form
  # and Kubernetes) says each volume's paths on both, and an override names
  # only volumes it has.
  volumeErrors =
    name:
    let
      e = entries.${name};
      app = withSettings name {
        host = "${name}.example.org";
        node = null;
        runtime = "kubernetes";
        proxies = [ ];
      };
      raw =
        let
          v = e.volumes or { };
        in
        if lib.isFunction v then v app else v;
      o = handoverOf name app;
      both = e ? native && lib.elem "kubernetes" (runtimesOf e);
      where = "catalog entry ${name}";
    in
    lib.optional (e ? native.state || e ? stateMap || e ? migrate || e ? native.noBackup)
      "${where}: native.state, native.noBackup, stateMap and migrate are now `volumes` (volumes.<name> = { size; native; kubernetes; backup ? true; }) and catalog/handover/<name>.nix (convert): docs/catalog-entries.md"
    ++ lib.concatLists (
      lib.mapAttrsToList (
        v: d:
        lib.optional (!(d ? size)) "${where}: volumes.${v} needs a size"
        ++ lib.optional (
          both && !(d ? native)
        ) "${where}: volumes.${v} needs its native path (it runs both natively and on Kubernetes)"
        ++ lib.optional (
          both && kinds.${name} != "nixos-image" && !(d ? kubernetes) && !(d ? native)
        ) "${where}: volumes.${v} needs its path on Kubernetes"
      ) raw
    )
    # Its overrides' own names, conversion and hooks.
    ++ handover.handoverErrors {
      who = where;
      handover = o;
      pairs = pairsOfEntry name app;
    }
    ++ map (v: "${where}: its handover overrides name volumes.${v}, which it doesn't have") (
      lib.attrNames (removeAttrs (o.volumes or { }) (lib.attrNames raw))
    )
    ++ map (v: "${where}: its handover overrides name claims.${v}, which it doesn't have") (
      lib.attrNames (removeAttrs (o.claims or { }) (lib.attrNames raw))
    )
    ++
      lib.optional (kinds.${name} == "chart" && (e.kubernetes app) ? backupClaims)
        "${where}: its chart's backupClaims are now volumes (volumes.<name> = { size; kubernetes; }), each given to the chart through claims.<name> in its handover overrides: nixlab makes the claim and backs it up"
    ++ lib.optionals (kinds.${name} == "chart") (
      map
        (
          v:
          "${where}: volumes.${v} needs claims.${v} in its handover overrides (the chart's value that takes nixlab's claim, e.g. \"persistence.existingClaim\")"
        )
        (
          lib.attrNames (
            removeAttrs (lib.filterAttrs (_: d: !(d ? kubernetes && d.kubernetes == null)) raw) (
              lib.attrNames (o.claims or { })
            )
          )
        )
    );

  # An entry's own Secrets (its `secrets`: { <secret>.<key> = { generate =
  # 24; }; }, a key's value made like the platform's generated ones; or the
  # name of a value you set). Each <secret> is the Secret <app>-<secret> in
  # the app's namespace (secrets/k8s/<app>/<app>-<secret>.yaml: a file of
  # its own, which CI can generate), each key a value named
  # <app>_<secret>_<key> (`nixlab secrets get`), unless it names one. The
  # NixOS form reads each key from a file, app.secretFiles.<secret>.<key>:
  # on Kubernetes the Secret mounted in its pod, natively sops-nix's copy on
  # its node; root's, read with LoadCredential (or as root).
  secrets = rec {
    of = app: entries.${app}.secrets or { };
    secretName = app: secret: "${app}-${secret}";
    valueName =
      app: secret: key:
      lib.replaceStrings [ "-" ] [ "_" ] "${app}_${secret}_${key}";
    # nixlab.appSecrets keys: generated, or a value of yours, by name.
    keysOf =
      app: secret: keys:
      lib.mapAttrs (
        key: v:
        let
          value = if builtins.isString v then { name = v; } else v;
        in
        value // { name = value.name or (valueName app secret key); }
      ) keys;
    # Where its NixOS image mounts each Secret (a directory of its keys).
    dir = secret: "/nixlab/secrets/${secret}";
    # Natively, sops-nix's name for a key (its file is /run/secrets/<it>).
    sopsName =
      app: secret: key:
      "nixlab-${app}-${secret}-${key}";
    pathOf =
      {
        app,
        runtime,
        secret,
        key,
      }:
      if runtime == "native" then "/run/secrets/${sopsName app secret key}" else "${dir secret}/${key}";
    # app.secretFiles: each key's file, where the app runs.
    filesOf =
      app: runtime:
      lib.mapAttrs (
        secret: keys:
        lib.mapAttrs (
          key: _:
          pathOf {
            inherit
              app
              runtime
              secret
              key
              ;
          }
        ) keys
      ) (of app);
  };

  # --- Versions: which side follows which -----------------------------------
  #
  # An entry with both a NixOS form and an image runs the same release on
  # both (a database migrated by a newer one may not open in an older one,
  # so a runtime switch would be one-way). Its `version` says which side is
  # the source of truth, and `nix run .#fix` (in CI, on every Renovate
  # branch, the weekly flake.lock update among them) moves the other:
  #   version = {
  #     follows = "nixpkgs";    # (the default) or "image"
  #     image = "<name>";       # its pin, pins/default.nix images.<name> (default: the entry's name)
  #     tagPrefix = "";         # its image's tag is tagPrefix + version + tagSuffix
  #     tagSuffix = "";         #   (e.g. "-rootless", "-slim")
  #     # follows = "nixpkgs": nixpkgs' package's version is the truth; fix
  #     # pins the image's tag to it (and its digest), Renovate never bumps
  #     # the tag (its digest still).
  #     package = "<name>";     # its nixpkgs attribute (default: the entry's name)
  #     # follows = "image": the image's tag is the truth (Renovate bumps it);
  #     # its native package is overridden to that version, built from:
  #     sources.<source> = {
  #       owner; repo;          # its GitHub repository, at tag tagPrefix + version
  #       tagPrefix ? "";
  #       npm ? false;          # its npm dependencies (fetchNpmDeps)
  #       cargo ? false;        # its Cargo dependencies (fetchCargoVendor)
  #       nuget ? false;        # its .NET dependencies (passthru.fetch-deps)
  #     };
  #     override = { pkgs, version, sources }: <its package at version>;
  #     # sources.<source> = { src; npmDeps; cargoDeps; nugetDeps; }, from the
  #     # hashes fix wrote (pins/lock.json native.<app>, its nuget source's
  #     # dependencies at native.<app>.nuget.<source>).
  #   };
  # Optional: without it nothing follows (the parity check still compares
  # what the entry says). Its NixOS form gets app.nativePackage, a function
  # of pkgs: its package at that version.
  versionKeys = [
    "follows"
    "image"
    "package"
    "tagPrefix"
    "tagSuffix"
    "sources"
    "override"
  ];
  sourceKeys = [
    "owner"
    "repo"
    "tagPrefix"
    "npm"
    "cargo"
    "nuget"
  ];
  versionWith =
    name: v:
    {
      follows = "nixpkgs";
      image = name;
      package = name;
      tagPrefix = "";
      tagSuffix = "";
      override = null;
    }
    // v
    // {
      sources = lib.mapAttrs (
        _: s:
        {
          tagPrefix = "";
          npm = false;
          cargo = false;
          nuget = false;
        }
        // s
      ) (v.sources or { });
    };
  # An entry's version, with its defaults (null: it has none).
  versionOf =
    name:
    let
      v = entries.${name}.version or null;
    in
    if builtins.isAttrs v then versionWith name v else null;

  # "registry/repository:tag@sha256:..." -> { repo; tag; }
  refParts =
    ref:
    let
      base = lib.head (lib.splitString "@" ref);
      m = builtins.match "(.*[^/]):([^:/]+)" base;
    in
    if m == null then
      {
        repo = base;
        tag = "latest";
      }
    else
      {
        repo = lib.elemAt m 0;
        tag = lib.elemAt m 1;
      };

  # What `nix run .#fix` does for one entry (pure: the tool acts on it, and
  # the catalog-versions check tests it). version: versionOf's; ref: its
  # image's pin; lock: pins/lock.json native.<app> (null: none; its .NET
  # dependencies, when it has a nuget source, at lock.nuget.<source>); pkgs:
  # nixpkgs (null: its package's version isn't known).
  #   follows = "nixpkgs": { packageVersion; wantTag; update; } (update: the
  #     image's tag to move to wantTag)
  #   follows = "image": { version; sources.<s> = { owner; repo; tag; npm;
  #     cargo; nuget; }; missing; stale; } (stale: the hashes to compute
  #     again, missing says which)
  planFor =
    {
      name,
      version,
      ref,
      lock ? null,
      pkgs ? null,
    }:
    let
      inherit (refParts ref) repo tag;
      common = {
        inherit (version) follows image;
        inherit repo tag;
      };
    in
    if version.follows == "nixpkgs" then
      let
        pkg = if pkgs == null then null else lib.attrByPath (lib.splitString "." version.package) null pkgs;
        packageVersion = if pkg == null then null else pkg.version;
        wantTag =
          if packageVersion == null then null else version.tagPrefix + packageVersion + version.tagSuffix;
      in
      common
      // {
        inherit (version) package;
        inherit packageVersion wantTag;
        update = wantTag != null && wantTag != tag;
      }
    else
      let
        imageVersion = lib.removeSuffix version.tagSuffix (lib.removePrefix version.tagPrefix tag);
        current = lock != null && (lock.version or null) == imageVersion;
        kinds = s: [ "src" ] ++ lib.optional s.npm "npmDeps" ++ lib.optional s.cargo "cargoDeps";
        missing = lib.concatLists (
          lib.mapAttrsToList (
            sn: s:
            map (k: "${sn}.${k}") (lib.filter (k: !current || !(lock.sources.${sn} or { }) ? ${k}) (kinds s))
            ++ lib.optional (
              s.nuget && (!current || !((lock.nuget or { }) ? ${sn}))
            ) "${sn}.nugetDeps (pins/lock.json native.${name}.nuget.${sn})"
          ) version.sources
        );
      in
      common
      // {
        version = imageVersion;
        sources = lib.mapAttrs (_: s: {
          inherit (s)
            owner
            repo
            npm
            cargo
            nuget
            ;
          tag = s.tagPrefix + imageVersion;
        }) version.sources;
        inherit missing;
        stale = missing != [ ];
      };

  # Every entry's plan (those with a version, and its image pinned).
  versionPlan =
    {
      pkgs ? null,
    }:
    lib.mapAttrs
      (
        name: version:
        planFor {
          inherit name version pkgs;
          ref = images.${version.image};
          lock = native.lock.${name} or null;
        }
      )
      (
        lib.filterAttrs (_: v: v != null && images ? ${v.image}) (
          lib.mapAttrs (name: _: versionOf name) entries
        )
      );

  # An image follower's sources at its image's version, by the hashes fix
  # wrote; a placeholder hash (lib.fakeHash) for one not written yet, or for
  # another version (its build then fails, saying the hash: fix takes it
  # from there). { <source> = { src; npmDeps; cargoDeps; nugetDeps; }; }
  nativeSourcesOf =
    name: pkgs:
    let
      v = versionOf name;
      plan = (versionPlan { }).${name};
      locked = native.lock.${name} or { };
      current = (locked.version or null) == plan.version;
      hashOf = sn: k: if current then locked.sources.${sn}.${k} or lib.fakeHash else lib.fakeHash;
    in
    lib.mapAttrs (
      sn: s:
      let
        src = pkgs.fetchFromGitHub {
          inherit (s) owner repo;
          tag = s.tagPrefix + plan.version;
          hash = hashOf sn "src";
        };
      in
      {
        inherit src;
        npmDeps =
          if s.npm then
            pkgs.fetchNpmDeps {
              name = "${sn}-${plan.version}-npm-deps";
              inherit src;
              hash = hashOf sn "npmDeps";
            }
          else
            null;
        cargoDeps =
          if s.cargo then
            pkgs.rustPlatform.fetchCargoVendor {
              name = "${sn}-${plan.version}-vendor";
              inherit src;
              hash = hashOf sn "cargoDeps";
            }
          else
            null;
        # Its .NET dependencies, pins/lock.json native.${name}.nuget.${sn}
        # (until fix wrote its own: none, which fetch-deps doesn't need). A
        # file of its own (builtins.toFile, not an import of the lock
        # itself): buildDotnetModule only gets passthru.fetch-deps, which
        # fix runs to write that list, when nugetDeps is a path.
        nugetDeps =
          if s.nuget then
            builtins.toFile "${name}-${sn}-nuget-deps.json" (builtins.toJSON (locked.nuget.${sn} or [ ]))
          else
            null;
      }
    ) v.sources;

  # An entry's native package at the version it follows: nixpkgs' own
  # (follows = "nixpkgs"), or its override at its image's version.
  nativePackageOf =
    name: pkgs:
    let
      v = versionOf name;
    in
    if v.follows == "image" then
      v.override {
        inherit pkgs;
        inherit ((versionPlan { }).${name}) version;
        sources = nativeSourcesOf name pkgs;
      }
    else
      lib.attrByPath (lib.splitString "." v.package)
        (throw "catalog entry ${name}: version.package: nixpkgs has no ${v.package}")
        pkgs;

  # What's wrong with an entry's meta.title, meta.icon and meta.tier (every
  # entry, whether any app of it is enabled or not: the catalog-site output
  # and the website's Apps page build from every one of them).
  metaErrors =
    name:
    let
      m = entries.${name}.meta or { };
      where = "catalog entry ${name}: meta";
    in
    lib.optional (
      m ? title && !builtins.isString m.title
    ) "${where}.title is a string (its display name), or left out"
    ++ lib.optional (
      m ? icon && !builtins.isString m.icon
    ) "${where}.icon is a string (its name in pins/default.nix icons.names), or left out"
    ++
      lib.optional (m ? icon && builtins.isString m.icon && !(icons ? ${m.icon}))
        "${where}.icon: pins/default.nix icons.names has no \"${m.icon}\" (svg/${m.icon}.svg in homarr-labs/dashboard-icons): add it, then run `nix run .#fix`"
    ++ tierErrors name;

  # Every catalog tier, and what's wrong with an entry's meta.tier: required
  # (extraCatalog entries default to "standard" already, in `load` above),
  # one of `tiers`, and (tier = "popular" only) its requirements, derived
  # from the entry's own data, never a list of app names (docs/catalog-
  # entries.md, "Catalog tiers"):
  #   popular   full runtime switching: a NixOS form (native) and a real
  #             Kubernetes side of its own (kubernetes: a chart or image,
  #             not only a NixOS image fallback), parity (the defaults they
  #             share), and its data carried between them by default
  #             (handover: dataAndSwitching's movable).
  #   standard  one recommended form: no extra requirement beyond every
  #             entry's own (native+volumes, or a Kubernetes-only module,
  #             checked elsewhere) - having both sides already is fine, it
  #             just isn't required, and promoting it is a maintainer's
  #             call (demand), not automatic.
  # Both tiers: its own generated page and the generic catalog VM test
  # (every entry already gets both), and its import section (importOf,
  # importErrors below).
  tiers = [
    "popular"
    "standard"
  ];
  tierErrors =
    name:
    let
      e = entries.${name};
      m = e.meta or { };
      where = "catalog entry ${name}: meta.tier";
      hasBothSides = e ? native && e ? kubernetes;
      switching =
        dataAndSwitching.${name} or {
          movable = true;
          reason = null;
        };
    in
    if !(m ? tier) then
      [ "${where} is required: \"popular\" or \"standard\" (docs/catalog-entries.md, \"Catalog tiers\")" ]
    else if !lib.elem m.tier tiers then
      [
        "${where} is \"popular\" or \"standard\", not ${builtins.toJSON m.tier} (docs/catalog-entries.md, \"Catalog tiers\")"
      ]
    else if m.tier != "popular" then
      [ ]
    else
      lib.optional (!hasBothSides)
        "${where}: \"popular\" needs full runtime switching: both a NixOS form (native) and a real Kubernetes side of its own (kubernetes: a chart or an image, not only a NixOS image fallback)"
      ++ lib.optional (
        !(e ? parity)
      ) "${where}: \"popular\" needs parity (the defaults its two sides share, checked by catalog-parity)"
      ++
        lib.optional (hasBothSides && !switching.movable)
          "${where}: \"popular\" needs its data carried between runtimes by default (handover): ${toString switching.reason}";

  # What's wrong with an entry's version.
  versionErrors =
    name:
    let
      e = entries.${name};
      raw = e.version or null;
      v = versionOf name;
      where = "catalog entry ${name}: version";
      unknown =
        what: set: known:
        map (k: "${where}${what}.${k} isn't one of its settings (${lib.concatStringsSep ", " known})") (
          lib.attrNames (removeAttrs set known)
        );
    in
    if raw == null then
      [ ]
    else if !builtins.isAttrs raw then
      [
        "${where} is a set: { follows = \"nixpkgs\" (or \"image\"); ... } (docs/catalog-entries.md)"
      ]
    else
      unknown "" raw versionKeys
      ++ lib.optional (
        !lib.elem v.follows [
          "nixpkgs"
          "image"
        ]
      ) "${where}.follows is \"nixpkgs\" or \"image\", not ${builtins.toJSON v.follows}"
      ++ lib.optional (
        !(e ? native)
      ) "${where}: only an entry with a NixOS form (native) has a version to follow"
      ++ lib.optional (!(images ? ${v.image})) "${where}.image: pins/default.nix has no images.${v.image}"
      ++ lib.optionals (v.follows == "image") (
        lib.optional (v.sources == { })
          "${where}.sources: follows = \"image\" needs what its native package is built from (sources.<name> = { owner; repo; ... })"
        ++
          lib.optional (!lib.isFunction v.override)
            "${where}.override: follows = \"image\" needs override = { pkgs, version, sources }: <its package at that version>"
        ++ lib.concatLists (
          lib.mapAttrsToList (
            sn: s:
            unknown ".sources.${sn}" s sourceKeys
            ++ lib.optional (
              !(s ? owner && s ? repo)
            ) "${where}.sources.${sn} needs owner and repo (its GitHub repository)"
          ) (raw.sources or { })
        )
        ++ lib.optional (
          lib.length (lib.filter (s: s.nuget) (lib.attrValues v.sources)) > 1
        ) "${where}.sources: only one of them can have nuget = true (fix runs its package's fetch-deps)"
      );

  # The default app importOf reads for a name: the catalog page's own (no
  # lab, the default settings), like dataAndSwitching's and volumeErrors'
  # above, with one difference: kubernetesSide = "chart" (an entry with
  # that setting of its own, e.g. catalog/nextcloud.nix, catalog/immich.nix
  # - withSettings filters it out for every other entry) picks its real
  # Kubernetes side's own image over the default NixOS-image fallback, so
  # the recognized path mapping is the official image's actual layout,
  # whichever side a lab's own settings pick.
  importDefaultApp =
    name:
    withSettings name {
      host = "${name}.example.org";
      node = null;
      runtime = "kubernetes";
      proxies = [ ];
      kubernetesSide = "chart";
    };

  # An entry's import contract (docs/catalog-entries-writing.md, "The import
  # section"): recognition (the images it already pins, then its declared
  # alternatives, each with its own path mapping), database and after.
  # Required of every entry, whichever tier (importErrors below); mostly
  # derived, from its version (versionOf) and its volumes (volumesOf, with
  # the catalog page's own default settings, like dataAndSwitching's).
  importOf =
    name:
    importLib.importOf {
      inherit images;
      entry = entries.${name};
      version = versionOf name;
      volumes = volumesOf name (importDefaultApp name);
    };

  # What's wrong with an entry's own `import` (lib/catalog/import.nix).
  importErrors =
    name:
    importLib.importErrors {
      inherit name images;
      entry = entries.${name};
      version = versionOf name;
    };

  # The image's name and tag, from what decides its contents: the app's
  # settings, its catalog entry, the image's builder and nixpkgs (not the
  # build's output path: the render and the nodes evaluate it with different
  # pkgs instances).
  tagOf =
    {
      name,
      settings,
      nixpkgs,
    }:
    builtins.substring 0 16 (
      builtins.hashString "sha256" (
        builtins.toJSON (
          {
            inherit name nixpkgs;
            # (Where it runs, who reaches it and the overrides of a Kubernetes
            # side it doesn't have don't change the image. Your NixOS
            # overrides are hashed under their name before apps.<name>.native,
            # so images keep their tags.)
            settings =
              removeAttrs settings [
                "node"
                "exposure"
                "vpnGroups"
                "allowFrom"
                "calls"
                "isolation"
                "kubernetes"
                "native"
                "handover"
              ]
              // lib.optionalAttrs (settings ? native) { nixos = settings.native; };
            # The entry's source: its file, or its directory, every file in it
            # (an entry in catalog/<name>/ may import helpers next to it). An
            # entry given inline: the file it's written in (files it imports
            # aren't seen: give it a file or directory of its own for that).
            entry =
              let
                src = sources.${name} or null;
                pos = builtins.unsafeGetAttrPos "native" entries.${name};
              in
              if src != null then
                hashSource src
              else if pos == null then
                ""
              else
                builtins.hashFile "sha256" pos.file;
            builder = builtins.hashFile "sha256" ./oci.nix;
          }
          # What its package follows was built from (version.follows =
          # "image"): its hashes, outside the entry (its .NET dependencies
          # among them, pins/lock.json native.${name}.nuget: part of lock
          # already).
          // lib.optionalAttrs (native.lock ? ${name}) { lock = native.lock.${name}; }
        )
      )
    );

  # A file's hash (the same as hashFile's, so a one-file entry's tag doesn't
  # change), or a directory's: its files' names and hashes.
  hashSource =
    p:
    if builtins.readFileType p == "directory" then
      builtins.hashString "sha256" (
        builtins.toJSON (lib.mapAttrs (n: _: hashSource (p + "/${n}")) (builtins.readDir p))
      )
    else
      builtins.hashFile "sha256" p;
}
