# Every namespace has one writer: one app declares its Namespace object (Argo
# CD) or one Kustomization does (Flux), and no app's Argo CD managed namespace
# metadata writes over it. Two writers kept an app OutOfSync for good
# (nixlab-secrets' Namespace nextcloud, rewritten by Nextcloud's app at each
# of its syncs). And what that leaves intact: the namespaces' nixlab mark
# (the master's tidying up, modules/nixos/cluster/leftovers.nix), Secrets'
# namespaces existing before their Secrets on a fresh cluster, VolSync's
# annotation, and native-only labs' Secret files.
{
  lib,
  labs,
  catalogKube,
  mkTestLab,
  foreignLabArgs,
  expect,
  is,
}:

let
  marks = import ../../lib/cluster/leftovers.nix;

  # A lab heavy on catalog apps: Nextcloud, Jellyfin, Vaultwarden and the
  # template's example (Uptime Kuma), with per-app backups (VolSync's
  # annotation, Secrets in the apps' namespaces).
  catalogHeavyArgs = {
    overrides = {
      backups = {
        target = "s3://homelab-backup@auto/longhorn";
        s3Endpoint = "https://r2.example.com";
        apps.enable = true;
      };
      apps = {
        nextcloud = {
          enable = true;
          nixosImage = true;
        };
        jellyfin = {
          enable = true;
          nixosImage = true;
        };
        vaultwarden.enable = true;
      };
    };
    extraAppModules = [ ../../template/apps/_example.nix ];
  };
  flux = lab: lib.recursiveUpdate lab { overrides.gitops.engine = "flux"; };
  catalogHeavy = mkTestLab catalogHeavyArgs;
  catalogHeavyFlux = mkTestLab (flux catalogHeavyArgs);

  # A namespace an app declares itself (myapp), with a backed-up volume in
  # it and a Secret of yours: nixlab's Secrets there (the volume's VolSync
  # credentials) wait for it with yours, nixlab-secrets doesn't declare it.
  ownedArgs = foreignLabArgs // {
    overrides.backups = {
      target = "s3://homelab-backup@us-east-1/apps";
      s3Endpoint = "http://192.168.1.1:9000";
      apps = {
        enable = true;
        volumes = [ "myapp/data" ];
      };
    };
  };
  owned = mkTestLab ownedArgs;
  ownedFlux = mkTestLab (flux ownedArgs);

  env = lab: lab.nixidyEnv.config;
  applications = lab: removeAttrs (env lab).applications [ "__bootstrap" ];
  namespacesIn = objects: map (o: o.metadata.name) (lib.filter (o: o.kind == "Namespace") objects);
  # Who declares each Namespace: the apps (Argo CD Applications, or Flux
  # Kustomizations of the same names), and with Flux its root Kustomization
  # ("apps": flux-apps/, the apps' namespaces no app declares).
  fluxRoot =
    lab:
    map (f: builtins.fromJSON f.text) (
      lib.attrValues (
        lib.filterAttrs (path: _: lib.hasPrefix "flux-apps/" path) (env lab).nixidy.extraFiles
      )
    );
  declarers = lab: lib.mapAttrs (_: app: namespacesIn app.objects) (applications lab);
  fluxDeclarers = lab: declarers lab // { apps = namespacesIn (fluxRoot lab); };
  declarersOf =
    lab: ns: lib.attrNames (lib.filterAttrs (_: names: lib.elem ns names) (declarers lab));
  allDeclared = lab: lib.unique (lib.concatLists (lib.attrValues (declarers lab)));
  twiceIn =
    by:
    let
      all = lib.concatLists (lib.attrValues by);
    in
    lib.filter (ns: lib.length (lib.filter (n: n == ns) all) > 1) (lib.unique all);

  # Argo CD's second writer: an app's managed namespace metadata on a
  # namespace an app declares as an object.
  doubleWritten =
    lab:
    lib.attrNames (
      lib.filterAttrs (
        _: app: app.syncPolicy.managedNamespaceMetadata != null && lib.elem app.namespace (allDeclared lab)
      ) (applications lab)
    );

  # Each app's namespace carries nixlab's mark, from its one writer: a
  # rendered Namespace object (after the transforms; with Flux, flux-apps/'s
  # too) or Argo CD's managed namespace metadata.
  rendered = lab: lib.concatLists (lib.attrValues (env lab).build._transformedObjects);
  renderedNamespace =
    lab: ns: lib.findFirst (o: o.kind == "Namespace" && o.metadata.name == ns) null (rendered lab);
  marked =
    o:
    lib.all (k: (o.metadata.labels.${k} or null) == marks.namespaceLabels.${k}) (
      lib.attrNames marks.namespaceLabels
    );
  unmarkedWith =
    { argo, objects }:
    lab:
    let
      # (nixidy's app-of-apps: Argo CD's own, unused with Flux.)
      apps = removeAttrs (applications lab) [ "apps" ];
      viaArgo =
        ns:
        argo
        && lib.any (
          app:
          app.namespace == ns
          && app.syncPolicy.managedNamespaceMetadata != null
          && app.syncPolicy.managedNamespaceMetadata.labels == marks.namespaceLabels
        ) (lib.attrValues apps);
      viaObject = ns: lib.any (o: o.kind == "Namespace" && o.metadata.name == ns && marked o) objects;
    in
    lib.filter (ns: !(viaArgo ns) && !(viaObject ns)) (
      lib.subtractLists marks.systemNamespaces (
        lib.unique (map (app: app.namespace) (lib.attrValues apps))
      )
    );
  unmarked =
    lab:
    unmarkedWith {
      argo = true;
      objects = rendered lab;
    } lab;
  unmarkedFlux =
    lab:
    unmarkedWith {
      argo = false;
      objects = rendered lab ++ fluxRoot lab;
    } lab;

  # A Secret's namespace exists before it on a fresh cluster: nixlab-secrets
  # (the first wave) declares every namespace its Secrets go in, or an
  # earlier app does; nixlab-secrets-apps (your apps' wave, retrying) finds
  # its namespaces declared or created by an app.
  secretNamespaces =
    lab: app:
    lib.unique (
      map (path: lib.elemAt (lib.splitString "/" path) 2) (
        lib.filter (lib.hasPrefix "${app}/secrets/") (lib.attrNames (env lab).nixidy.extraFiles)
      )
      ++ map (o: o.metadata.namespace) (
        lib.filter (o: o.kind == "Secret") ((env lab).applications.${app}.objects or [ ])
      )
    );
  platformUnready =
    lab:
    let
      apps = applications lab;
      wave = apps.nixlab-secrets.syncWave;
      earlier = lib.concatLists (
        lib.mapAttrsToList (_: app: lib.optionals (app.syncWave < wave) (namespacesIn app.objects)) apps
      );
    in
    lib.filter (ns: !(lib.elem ns (namespacesIn apps.nixlab-secrets.objects ++ earlier))) (
      secretNamespaces lab "nixlab-secrets"
    );
  appsUnready =
    lab:
    let
      apps = applications lab;
    in
    lib.filter (
      ns: !(lib.elem ns (allDeclared lab ++ map (app: app.namespace) (lib.attrValues apps)))
    ) (secretNamespaces lab "nixlab-secrets-apps");

  argoLabs = {
    inherit (labs) default app-backups;
    inherit catalogKube catalogHeavy owned;
    foreign = mkTestLab foreignLabArgs;
  };
  fluxLabs = {
    inherit (labs) flux;
    inherit catalogHeavyFlux ownedFlux;
  };
  report =
    what: name: list:
    is (list == [ ]) "${name}: ${what}${lib.optionalString (list != [ ]) " (${toString list})"}";
in
{
  namespaces-one-owner = expect "namespaces-one-owner" (
    lib.concatLists (
      lib.mapAttrsToList (name: lab: [
        (report "no Namespace is declared by two applications" name (twiceIn (declarers lab)))
        (report "no app's Argo CD namespace metadata writes over a declared Namespace" name (
          doubleWritten lab
        ))
        (report "every app's namespace carries nixlab's mark, from its one writer" name (unmarked lab))
        (report "nixlab-secrets' Secrets find their namespaces when it syncs" name (platformUnready lab))
        (report "nixlab-secrets-apps' Secrets find their namespaces declared or created" name (
          appsUnready lab
        ))
      ]) argoLabs
    )
    ++ lib.concatLists (
      lib.mapAttrsToList (name: lab: [
        (report "no Namespace is declared by two Kustomizations (flux-apps/ included)" name (
          twiceIn (fluxDeclarers lab)
        ))
        (report "every app's namespace carries nixlab's mark" name (unmarkedFlux lab))
        (report "nixlab-secrets' Secrets find their namespaces when it syncs" name (platformUnready lab))
      ]) fluxLabs
    )
    ++ [
      # The live case: Nextcloud's namespace, with Secrets of the platform
      # (its backups') and of the app.
      (is (
        declarersOf catalogHeavy "nextcloud" == [ "nixlab-secrets" ]
        && (applications catalogHeavy).nextcloud.syncPolicy.managedNamespaceMetadata == null
        &&
          (applications catalogHeavy).nextcloud.syncPolicy.syncOptions.createNamespace
          == "CreateNamespace=true"
      ) "Nextcloud's namespace: nixlab-secrets declares it, the app only creates it if it's missing")
      (is (
        let
          o = renderedNamespace catalogHeavy "nextcloud";
        in
        o.metadata.annotations."volsync.backube/privileged-movers" == "true"
        && lib.hasInfix "Prune=false" o.metadata.annotations."argocd.argoproj.io/sync-options"
        && lib.hasInfix "IgnoreExtraneous" o.metadata.annotations."argocd.argoproj.io/compare-options"
        && o.metadata.labels == marks.namespaceLabels
      ) "its one object: VolSync's annotation, never pruned or deleted, nixlab's mark")
      # A namespace an app declares itself.
      (is (
        declarersOf owned "myapp" == [ "myapp" ]
        &&
          (renderedNamespace owned "myapp").metadata.annotations."volsync.backube/privileged-movers" == "true"
        &&
          (renderedNamespace owned "myapp").metadata.labels."pod-security.kubernetes.io/enforce" == "baseline"
      ) "a namespace its app declares: that app's object only, with VolSync's annotation added")
      (is (
        lib.elem "myapp" (secretNamespaces owned "nixlab-secrets-apps")
        && !(lib.elem "myapp" (secretNamespaces owned "nixlab-secrets"))
      ) "nixlab's Secrets there (VolSync's) wait for it with yours, in nixlab-secrets-apps")
      # Native-only: the Secrets' files (natively read, e.g. Pi-hole's
      # admin password) are untouched.
      (is (lib.any (s: s.namespace == "pihole-system")
        (env labs.catalog).nixlab.secrets.declared
      ) "native-only: Pi-hole's Secret is still declared, in its namespace's directory")
    ]
  );
}
