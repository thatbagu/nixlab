# What the tools need to know about the apps, from the render: each native
# app and each Kubernetes app's volumes (move-app), and every route (routes).
# With pkgs and userVars, NixOS-module apps (native ones, and the catalog's
# on Kubernetes) also get nativeDirs: each state path as their node keeps it
# (lib/native-state.nix: DynamicUser services under /var/lib/private).
{
  lib,
  config,
  pkgs ? null,
  userVars ? null,
  stateVersion ? "24.05",
  extraCatalog ? null,
}:

let
  nativeState = import ../native-state.nix { inherit lib; };
  dirsOf =
    module: state:
    let
      dynamic = nativeState.dynamicStateDirs (
        nativeState.servicesOf { inherit pkgs module stateVersion; }
      );
    in
    lib.genAttrs state (nativeState.persisted dynamic);
  catalog =
    if userVars == null then
      null
    else
      import ../../modules/k8s/catalog.nix {
        inherit lib userVars extraCatalog;
      };
  # The catalog's apps on Kubernetes: their native form's directories.
  catalogDirs =
    if pkgs == null || catalog == null then
      { }
    else
      lib.listToAttrs (
        map (
          a:
          lib.nameValuePair a.name (
            dirsOf (catalog.nixosOf a.name a.settings) (lib.attrNames (catalog.stateOf a.name a.settings))
          )
        ) catalog.kubernetesApps
      );
in
{
  native = lib.mapAttrs (
    _: a:
    removeAttrs a [
      "nixos"
      "_module"
    ]
    // {
      module = a.nixos != null;
    }
    // lib.optionalAttrs (pkgs != null && a.nixos != null) { nativeDirs = dirsOf a.nixos a.state; }
  ) config.nixlab.nativeApps;
  # The catalog's apps (with userVars): how each one's data goes between
  # its runtimes (stateMap, migrate, move: modules/k8s/catalog.nix handover).
  catalog = if catalog == null then { } else catalog.handover;
  # Apps from a Compose file (nixlab.composeApp): move-app doesn't move them.
  compose = config.nixlab.composeApps or [ ];
  kubernetes = lib.filterAttrs (_: v: v.volumes != [ ]) (
    lib.mapAttrs (
      name: app:
      let
        d = lib.findFirst (o: o.kind == "Deployment" || o.kind == "StatefulSet") null app.objects;
        pod = if d == null then null else d.spec.template.spec;
        claimOf =
          name:
          (lib.findFirst (v: v.name == name) { } (pod.volumes or [ ])).persistentVolumeClaim.claimName
            or null;
      in
      lib.optionalAttrs (catalogDirs ? ${name}) { nativeDirs = catalogDirs.${name}; }
      // {
        namespace = if d == null then null else d.metadata.namespace;
        volumes =
          if d == null then
            [ ]
          else
            lib.filter (v: v.claim != null) (
              map (m: {
                path = m.mountPath;
                claim = claimOf m.name;
              }) ((lib.head pod.containers).volumeMounts or [ ])
            );
      }
    ) config.applications
  );
  # Every HTTPRoute, and every vpn app (served by the VPN, without one): its
  # hosts, who reaches it (exposure), the app, where it runs (and how: a
  # NixOS image is kind "nixos-image"), its volumes
  # and whether each is backed up (per-app backups).
  routes = lib.concatLists (
    lib.mapAttrsToList (
      app: a:
      let
        native = config.nixlab.nativeApps.${app} or null;
        # A catalog app's NixOS image says so (its Deployment's label).
        deployment = lib.findFirst (o: o.kind == "Deployment") null a.objects;
        kind = if deployment == null then null else deployment.metadata.labels."nixlab.dev/kind" or null;
        # Its volumes: claims, and a StatefulSet's from its templates
        # (<template>-<set>-<ordinal>, e.g. a chart's data-gitea-0).
        claims = lib.unique (
          map (o: o.metadata.name) (lib.filter (o: o.kind == "PersistentVolumeClaim") a.objects)
          ++ lib.concatMap (
            o:
            lib.concatMap (
              t:
              map (i: "${t.metadata.name}-${o.metadata.name}-${toString i}") (
                lib.range 0 ((if o.spec.replicas or null == null then 1 else o.spec.replicas) - 1)
              )
            ) (o.spec.volumeClaimTemplates or [ ])
          ) (lib.filter (o: o.kind == "StatefulSet") a.objects)
        );
        # What per-app backups cover (none with them off).
        backedUp = map (v: v.claim) (
          lib.filter (v: v.namespace == (a.namespace or app)) (config.nixlab.backupVolumesResolved or [ ])
        );
        # Its routes, and its vpn hosts (by the app's name, as the helpers
        # register them: <namespace>/<app>).
        reached =
          map (r: {
            hosts = r.spec.hostnames or [ ];
            namespace = r.metadata.namespace or a.namespace or app;
            exposure = r.metadata.annotations."nixlab.dev/exposure" or null;
          }) (lib.filter (o: o.kind == "HTTPRoute") a.objects)
          ++
            lib.mapAttrsToList
              (key: e: {
                inherit (e) hosts exposure;
                namespace = lib.head (lib.splitString "/" key);
              })
              (
                lib.filterAttrs (key: e: e.exposure == "vpn" && lib.last (lib.splitString "/" key) == app) (
                  config.nixlab.gateway.exposures or { }
                )
              );
      in
      map (r: {
        inherit app;
        inherit (r) hosts namespace exposure;
        runtime = if native != null then "native" else "kubernetes";
        inherit kind;
        node = if native != null then native.node else null;
        volumes = if native != null then native.state else claims;
        backedUp =
          if native != null then
            native.stateOn == "node" && (config.nixlab.nativeBackups or false)
          else
            claims != [ ] && lib.all (c: lib.elem c backedUp) claims;
      }) reached
    ) config.applications
  );
}
