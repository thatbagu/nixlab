# Where a NixOS-module app (natively) keeps its state on its node: a service
# with DynamicUser keeps /var/lib/<dir> in /var/lib/private/<dir> (/var/lib/
# <dir> is systemd's symlink to it), and that's the directory to persist,
# back up (modules/nixos/native/apps), and what the tools are told
# (lib/build/apps-data.nix).
{ lib }:

let
  # A service's StateDirectory= as a list of directories: NixOS takes a
  # string or a list, and systemd splits each value on spaces ("a b" is two).
  stateDirsOf =
    svc:
    lib.concatMap (v: lib.filter (d: d != "") (lib.splitString " " v)) (
      lib.toList (svc.serviceConfig.StateDirectory or [ ])
    );
  # A service's other declared paths under /var/lib, bare (relative to
  # it): ReadWritePaths= and WorkingDirectory=, besides its StateDirectory=
  # (stateDirsOf) - the other ways a unit can own a state path without a
  # StateDirectory= of its own.
  confinedDirsOf =
    svc:
    let
      sc = svc.serviceConfig or { };
      candidates =
        lib.concatMap (lib.splitString " ") (
          lib.filter (p: p != "") (lib.toList (sc.ReadWritePaths or [ ]))
        )
        ++ lib.optional (sc.WorkingDirectory or null != null) sc.WorkingDirectory;
    in
    stateDirsOf svc
    ++ lib.concatMap (
      p: lib.optional (lib.hasPrefix "/var/lib/" p) (lib.removePrefix "/var/lib/" p)
    ) candidates;
in
rec {
  # The module's systemd services, from the module evaluated on its own. (A
  # NixOS evaluation is costly, and Nix doesn't remember function calls:
  # evaluate it once per app and pass the result around.)
  servicesOf =
    {
      pkgs,
      module,
      stateVersion,
    }:
    (pkgs.nixos {
      imports = [ module ];
      boot.isContainer = true;
      system.stateVersion = stateVersion;
    }).config.systemd.services;

  # The StateDirectory= entries of its DynamicUser services.
  dynamicStateDirs =
    services:
    lib.concatMap (svc: lib.optionals (svc.serviceConfig.DynamicUser or false) (stateDirsOf svc)) (
      lib.attrValues services
    );

  # A state path (/var/lib/<dir>) as it's kept on the node, given those
  # (dynamicStateDirs).
  persisted =
    dynamicDirs: path:
    let
      dir = lib.removePrefix "/var/lib/" path;
    in
    if lib.hasPrefix "/var/lib/" path && lib.elem dir dynamicDirs then
      "/var/lib/private/${dir}"
    else
      path;

  # The systemd unit a NixOS-module app runs as (the one its backup stops,
  # its env goes to, nixlab logs shows), given its services (servicesOf):
  # the one it declares (a catalog entry's native.unit: e.g. Nextcloud's
  # phpfpm-nextcloud, its module having no nextcloud.service), else the
  # unit named like the app, else the first with its state directory, else
  # (none) one named like the app.
  unitOf =
    {
      name,
      state,
      services,
      unit ? null,
    }:
    let
      withState = lib.attrNames (
        lib.filterAttrs (
          _: s: lib.any (p: lib.elem (lib.removePrefix "/var/lib/" p) (stateDirsOf s)) state
        ) services
      );
    in
    "${
      if unit != null then
        unit
      else if services ? ${name} || withState == [ ] then
        name
      else
        lib.head withState
    }.service";

  # Every unit (<name>.service) to gate before an app's takeover restores
  # its data (modules/nixos/native/apps/handover.nix: before=/requiredBy=
  # on the takeover), so none of them can initialise a volume before it's
  # classified: the one unitOf names, any other service whose
  # StateDirectory=, ReadWritePaths= or WorkingDirectory= is one of its
  # state paths (confinedDirsOf: e.g. a second unit for a sidecar of its
  # own), and its own handoverUnits, for a unit the derivation can't find
  # that way (e.g. a database with no declarative confinement at all,
  # given its setup unit explicitly).
  handoverUnitsOf =
    {
      name,
      state,
      services,
      unit ? null,
      handoverUnits ? [ ],
    }:
    let
      owning = lib.attrNames (
        lib.filterAttrs (
          _: s: lib.any (p: lib.elem (lib.removePrefix "/var/lib/" p) (confinedDirsOf s)) state
        ) services
      );
    in
    lib.unique (
      [
        (unitOf {
          inherit
            name
            state
            services
            unit
            ;
        })
      ]
      ++ map (u: "${u}.service") owning
      ++ map (u: if lib.hasSuffix ".service" u then u else "${u}.service") handoverUnits
    );
}
