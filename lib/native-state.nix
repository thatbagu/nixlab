# Where a NixOS-module app (natively) keeps its state on its node: a service
# with DynamicUser keeps /var/lib/<dir> in /var/lib/private/<dir> (/var/lib/
# <dir> is systemd's symlink to it), and that's the directory to persist,
# back up (modules/nixos/native/apps), and what the tools are told
# (lib/build/apps-data.nix).
{ lib }:

{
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
    lib.concatMap (
      svc:
      let
        c = svc.serviceConfig or { };
        d = c.StateDirectory or [ ];
      in
      lib.optionals (c.DynamicUser or false) (if lib.isList d then d else lib.splitString " " d)
    ) (lib.attrValues services);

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
  # its env goes to, nixlab exec enters), given its services (servicesOf):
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
          _: s:
          lib.any (
            p: lib.elem (lib.removePrefix "/var/lib/" p) (lib.toList (s.serviceConfig.StateDirectory or [ ]))
          ) state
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
}
