{
  lib,
  config,
  charts,
  vars,
  nixlab,
  ...
}:

# Per-app backups (vars.nix backups.apps, docs/backups.md): VolSync backs up
# each app's volumes on their own with restic, on a schedule, into one
# repository per volume on the S3 target (<target>/volsync/<ns>-<claim>).
# Restore one app with nixlab-restore on a master. Unlike Longhorn's backups
# (backups.enable), they work on any storage, one machine included: on
# Longhorn, VolSync backs up a clone of the volume; on k3s' local storage, the
# volume itself (databases: their dumps, not their live files).
#
# It brings Kubernetes' volume snapshot API along (snapshot-controller),
# which VolSync needs and k3s doesn't ship.
#
# Which volumes: every nixlab.webApp's (storage = ..., but not those in
# storageNoBackup), nixlab's own apps' (Pi-hole, the VPN), and
# backups.apps.volumes. Their Secrets (repository, password, S3 keys) come
# from secrets.yaml through nixlab-secrets (core/secrets.nix).
let
  b = vars.backups;
  a = b.apps;
  # Without Kubernetes, only native apps are backed up (their nodes' restic
  # jobs: modules/nixos/native/apps), no VolSync.
  on = a.enable && vars.kube;
  inherit (lib) mkOption types;

  # The lab's DNS server's volume, if it has one (core/dns backupClaim).
  dnsClaim = (nixlab.core.dns.of { derived = vars; }).backupClaim;
  platform =
    lib.optional (vars.layers.pihole && dnsClaim != null) dnsClaim
    ++ lib.optional vars.layers.vpn {
      namespace = vars.namespaces.wireguard;
      claim = "wireguard-data";
    };
  listed = map (
    v:
    let
      p = lib.splitString "/" v;
    in
    {
      namespace = lib.head p;
      claim = lib.last p;
    }
  ) a.volumes;
  keyOf = v: "${v.namespace}/${v.claim}";
  # Every volume, keyed by "<namespace>/<claim>" (nixlab.backupVolumes):
  # the same volume declared more than once (by this file's own platform
  # and listed volumes, or by another module) merges when the values
  # agree, and fails loudly, naming both definitions, when they don't
  # (the module system's own option merging: no custom check needed).
  volumes = lib.attrValues config.nixlab.backupVolumes;

  # restic's settings, the same for every volume (and for the final backup
  # of a removed app's volume: nixos/cluster/leftovers.nix).
  mover = {
    # A crash-consistent clone where the storage can make one (Longhorn);
    # the volume itself otherwise.
    copyMethod = if vars.layers.longhorn then "Clone" else "Direct";
    storageClassName = vars.storageClass;
    # restic's cache: rebuilt from the repository when lost, so kept out
    # of Longhorn's nightly backups (below).
    cacheStorageClassName =
      if vars.layers.longhorn then noBackupClass.metadata.name else vars.storageClass;
    cacheCapacity = "1Gi";
  }
  // (
    if b.appendOnly then
      {
        # backups.appendOnly: the master prunes, with its own key
        # (nixos/cluster/backup-safety.nix); this key can't delete. VolSync
        # always runs restic forget (--keep-last 1 without a retain), and
        # prunes every pruneIntervalDays: a forget that keeps everything,
        # and a prune that never comes (100 years).
        retain.within = "100y";
        pruneIntervalDays = 36500;
      }
    else
      {
        pruneIntervalDays = 7;
        inherit (a) retain;
      }
  );

  replicationSource = v: {
    apiVersion = "volsync.backube/v1alpha1";
    kind = "ReplicationSource";
    metadata = {
      name = v.claim;
      inherit (v) namespace;
    };
    spec = {
      sourcePVC = v.claim;
      trigger.schedule = a.schedule;
      restic = {
        repository = "volsync-${v.claim}";
      }
      // mover;
    };
  };

  # Longhorn's class, but out of its nightly backups (backups.enable): a
  # volume with no recurring-job labels joins the "default" group, which
  # that job covers; this class gives its volumes a group of their own,
  # which no job uses. (VolSync takes only a class for its caches, no
  # labels.) Parameters as the chart's "longhorn" class.
  noBackupClass = {
    apiVersion = "storage.k8s.io/v1";
    kind = "StorageClass";
    metadata.name = "longhorn-nobackup";
    provisioner = "driver.longhorn.io";
    allowVolumeExpansion = true;
    reclaimPolicy = "Delete";
    volumeBindingMode = "Immediate";
    parameters = {
      numberOfReplicas = "3";
      staleReplicaTimeout = "30";
      fsType = "ext4";
      dataLocality = "disabled";
      dataEngine = "v1";
      recurringJobSelector = builtins.toJSON [
        {
          name = "nobackup";
          isGroup = true;
        }
      ];
    };
  };
in
{
  options.nixlab.backupVolumes = mkOption {
    type = types.attrsOf (
      types.submodule {
        options = {
          namespace = mkOption { type = types.str; };
          claim = mkOption { type = types.str; };
          repo = mkOption {
            type = types.nullOr types.str;
            default = null;
            description = "Its repository (<target>/volsync/<it>), when it isn't <namespace>-<claim>: a volume's, both runtimes', for a claim a chart names.";
          };
        };
      }
    );
    default = { };
    description = ''
      Volumes per-app backups cover (nixlab.webApp adds its own), keyed by
      "<namespace>/<claim>": the same volume declared by more than one
      module merges into one when they agree, and fails loudly, naming
      both definitions, when they don't (a plain NixOS option merge; no
      custom check).
    '';
  };

  options.nixlab.backupMover = mkOption {
    type = types.attrs;
    internal = true;
    readOnly = true;
    description = "restic's settings of every ReplicationSource (for nixos/cluster/leftovers.nix).";
  };

  options.nixlab.backupVolumesResolved = mkOption {
    type = types.listOf types.attrs;
    internal = true;
    readOnly = true;
    description = "Every volume per-app backups cover (for core/secrets.nix).";
  };

  config = lib.mkMerge [
    {
      docs.services.app-backups.summary = "Each app's own volumes, with restic, to S3: what carries data between runtimes.";
      nixlab.backupVolumes = lib.listToAttrs (
        map (v: lib.nameValuePair (keyOf v) v) (platform ++ listed)
      );
      nixlab.backupVolumesResolved = if on then volumes else [ ];
      nixlab.backupMover = mover;
    }

    (lib.mkIf on {
      # Kubernetes' volume snapshot API (CRDs and controller), which k3s
      # doesn't ship and VolSync's controller requires.
      applications.snapshot-controller = {
        namespace = "snapshot-controller";
        createNamespace = true;
        syncWave = 0;
        helm.releases.snapshot-controller = {
          chart = charts.piraeus.snapshot-controller;
          values = {
            controller.replicaCount = 1;
            # Its validating webhook needs certificates; the controller is enough.
            webhook.enabled = false;
          };
        };
      };

      applications.volsync = {
        namespace = "volsync-system";
        createNamespace = true;
        # Its CRDs before the ReplicationSources (app-backups).
        syncWave = 1;
        helm.releases.volsync = {
          chart = charts.backube.volsync;
          values = {
            manageCRDs = true;
            metrics.disableAuth = true;
          };
        };
      };

      applications.app-backups = {
        namespace = "volsync-system";
        syncWave = 6;
        yamls =
          assert lib.assertMsg (b.errors == [ ]) (lib.concatStringsSep "\n" b.errors);
          map builtins.toJSON (
            lib.optional vars.layers.longhorn noBackupClass ++ map replicationSource volumes
          );
      };
    })
  ];
}
