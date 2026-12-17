# Container apps' (nixos == null) images: Podman via oci-containers, their
# data directories, and a Compose app's other services (sidecars), sharing
# the app container's network.
{
  lib,
  nixlab,
  config,
  pkgs,
  hostname,
  nixidyEnv,
  userVars,
  derived,
  secretsDir ? null,
  ...
}:

let
  shared = import ./common.nix {
    inherit
      lib
      nixlab
      config
      pkgs
      hostname
      nixidyEnv
      userVars
      derived
      secretsDir
      ;
  };
  inherit (shared)
    mine
    containerApps
    dataDir
    volumeDir
    volumeOf
    composeVolumes
    ;
in
{
  config = lib.mkIf (mine != [ ]) {
    virtualisation.podman.enable = lib.mkIf (containerApps != [ ]) true;
    virtualisation.oci-containers.backend = "podman";
    virtualisation.oci-containers.containers =
      lib.listToAttrs (
        map (
          a:
          lib.nameValuePair a.name (
            {
              inherit (a) image;
              ports = [
                "${toString a.port}:${toString (if a.containerPort != null then a.containerPort else a.port)}"
              ];
              volumes = map (path: "${dataDir a path}:${path}") a.state ++ map (volumeOf a) a.volumes;
              environment = a.env;
              inherit (a) devices;
            }
            // lib.optionalAttrs (a.command != null) {
              entrypoint = lib.head a.command;
              cmd = lib.tail a.command;
            }
            // lib.optionalAttrs (a.command == null && a.args != null) {
              cmd = a.args;
            }
            // lib.optionalAttrs (a.hostAliases != [ ] || a.podmanOptions != [ ]) {
              extraOptions = map (h: "--add-host=${h}:127.0.0.1") a.hostAliases ++ a.podmanOptions;
            }
            // {
              environmentFiles = lib.optional (
                a.secretEnv != { }
              ) config.sops.templates."native-${a.name}.env".path;
            }
          )
        ) containerApps
      )
      # A Compose app's other services: in the app container's network
      # (--network=container:<app>), so they reach each other on localhost, as
      # in a Kubernetes pod. oci-containers has no pods; sharing the app
      # container's network needs no extra unit, and dependsOn orders them.
      # (Its /etc/hosts, with the services' names, comes along.)
      // lib.listToAttrs (
        lib.concatMap (
          a:
          lib.mapAttrsToList (
            svc: c:
            lib.nameValuePair "${a.name}-${svc}" (
              {
                inherit (c) image;
                environment = c.env;
                volumes = map (volumeOf a) c.volumes;
                dependsOn = [ a.name ];
                extraOptions = [ "--network=container:${a.name}" ] ++ c.podmanOptions;
              }
              // lib.optionalAttrs (c.command != null) {
                entrypoint = lib.head c.command;
                cmd = lib.tail c.command;
              }
              // lib.optionalAttrs (c.command == null && c.args != null) {
                cmd = c.args;
              }
            )
          ) a.sidecars
        ) containerApps
      );

    systemd.tmpfiles.rules = lib.concatMap (
      a:
      let
        owner = if a.owner == null then "root" else toString a.owner;
      in
      map (p: "d ${dataDir a p} 0750 ${owner} ${owner} -") a.state
      ++ map (v: "d ${volumeDir a v} 0755 root root -") (composeVolumes a)
    ) containerApps;

    # A Compose app's other services live in its container's network: they
    # restart with it.
    systemd.services = lib.listToAttrs (
      lib.concatMap (
        a:
        map (
          svc:
          lib.nameValuePair "podman-${a.name}-${svc}" {
            partOf = [ "podman-${a.name}.service" ];
          }
        ) (lib.attrNames a.sidecars)
      ) containerApps
    );
  };
}
