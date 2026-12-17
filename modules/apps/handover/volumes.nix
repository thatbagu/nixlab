# An app's volumes and their names: a volume's claim and restic repository,
# the marker repository, the old native-layout repository, and an app's
# volumes with their overrides' defaults filled in (modules/apps/handover).
{ lib, names }:

rec {
  # A volume's claim on Kubernetes ("<app>-<volume>", as a DNS label), and
  # its restic repository in both runtimes.
  claimOf = name: volume: names.dnsLabel "${name}-${volume}";
  repoOf =
    {
      namespace,
      name,
      volume,
    }:
    "${namespace}-${claimOf name volume}";
  # The marker repository, next to them (a dot: no volume's repository is
  # named so).
  markerOf = { namespace, name }: "${namespace}-${name}.handover";
  # Natively, before per-volume repositories: one per app, every path in it
  # (their absolute paths). Still read: its snapshots count as the app's
  # data being somewhere (takeover waits for it).
  oldRepoOf = { namespace, name }: "${namespace}-${name}";

  # An app's volumes with their defaults filled in, from what an entry (or a
  # nixlab.app) says, its overrides' `volumes` merged over them:
  #   size        on Kubernetes, its claim's
  #   native      its path natively (null: none, it runs only on Kubernetes)
  #   kubernetes  its path on Kubernetes (default: native's)
  #   backup      false: kept but left out of per-app backups (a database's
  #               live files, backed up as its dumps)
  #   subPath     { native; kubernetes; }: where its data is inside the
  #               volume on each side ("": the volume itself); on Kubernetes
  #               an image's container mounts that directory
  #   owner       { native; kubernetes; }: who restored data is given to
  #               (null: the default, the service's user natively, the
  #               pod's runAsUser on Kubernetes; "systemd": its
  #               StateDirectory=, to root, for systemd to give it;
  #               "<uid>:<gid>": chown -R)
  #   exclude     paths in it left out of a handover's snapshot (caches,
  #               transcodes)
  volumesOf =
    {
      volumes,
      overrides ? { },
    }:
    lib.mapAttrs (
      v: d:
      let
        o = lib.recursiveUpdate d (overrides.${v} or { });
      in
      {
        name = v;
        size = o.size or (throw "volumes.${v}: needs a size (\"1Gi\")");
        native = o.native or null;
        kubernetes = o.kubernetes or o.native or (throw "volumes.${v}: needs a path (native, kubernetes)");
        backup = o.backup or true;
        subPath = {
          native = o.subPath.native or "";
          kubernetes = o.subPath.kubernetes or "";
        };
        owner = {
          native = o.owner.native or null;
          kubernetes = o.owner.kubernetes or null;
        };
        exclude = o.exclude or [ ];
      }
    ) volumes;
  # A directory and a subPath in it.
  under = dir: sub: if sub == "" then dir else "${dir}/${sub}";
  # A volume's name from a path, for a migration from state paths: the
  # name its claim had ("/data" -> "data", "/var/lib/x" -> "var-lib-x").
  inherit (names) pathName;
}
