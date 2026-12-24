# The node side of backups (docs/backups.md):
# - k3s' etcd snapshots to S3 (backups.etcd), on every master with etcd:
#   their settings and keys linked into /etc/rancher/k3s/config.yaml.d/, which
#   `k3s etcd-snapshot` and a restore (nixlab restore-etcd) read too;
# - the backup maintenance, on the primary master (else the first node):
#   restic check of every repository, what's off-site counted, and with
#   backups.appendOnly the pruning the cluster's key can't do (with a key
#   from secrets.yaml, which the cluster never gets);
# - how old the newest off-site etcd snapshot is.
# Without appendOnly the master uses the cluster's own S3 keys (secrets/k8s/,
# which the nodes' key opens too).
{
  config,
  lib,
  pkgs,
  nixlab,
  hostname,
  userVars,
  derived,
  secretsDir ? null,
  ...
}:

let
  b = derived.backups;
  s3 = b.s3Location;
  etcd = b.etcdSnapshots;
  master = (nixlab.nodes.byHostname userVars hostname).master or false;

  primary = nixlab.nodes.primaryMaster userVars;
  maintenanceNode =
    if primary != null then
      primary.hostname
    else
      (lib.head (lib.sortOn (n: n.hostname) (nixlab.nodes.all userVars))).hostname;

  # The keys: the prune key (appendOnly, secrets.yaml), else the cluster's.
  haveKeys = b.appendOnly || (secretsDir != null && b.keysFile != null);
  keySecret =
    name: field:
    if b.appendOnly then
      { key = name; }
    else
      {
        sopsFile = secretsDir + "/${b.keysFile}.yaml";
        format = "yaml";
        key = "stringData/${field}";
      };

  etcdHere = etcd != null && master && haveKeys;
  etcdConfigFile = "/etc/rancher/k3s/config.yaml.d/60-nixlab-etcd-s3.yaml";
  maintenanceHere = b.needsMaintenance && hostname == maintenanceNode && haveKeys && s3 != null;
  resticHere = maintenanceHere && b.apps.enable && b.appsRepository != null && secretsDir != null;
  etcdMetricsHere = etcdHere && hostname == maintenanceNode;

  offsite =
    if b.enable && b.offsite.enable && b.isNfs then
      {
        server = b.nfsServer;
        path = b.nfsPath;
        dest = s3.root;
      }
    else
      null;

  tools = import ./backup-safety-tools.nix {
    inherit pkgs lib;
    s3 = {
      inherit (s3) root region endpoint;
    };
    envFile = config.sops.templates."nixlab-backup-s3.env".path;
    resticPasswordFile =
      if resticHere then config.sops.secrets.nixlab-backup-restic-password.path else null;
    reposBase = if resticHere then b.appsRepository.base else null;
    inherit (b) appendOnly;
    forgetArgs =
      lib.optionals ((b.apps.retain.within or null) != null) [
        "--keep-within"
        b.apps.retain.within
      ]
      ++ [
        "--keep-daily"
        (toString b.apps.retain.daily)
        "--keep-weekly"
        (toString b.apps.retain.weekly)
        "--keep-monthly"
        (toString b.apps.retain.monthly)
      ];
    inherit offsite;
    lockDays = b.immutable.days;
    # A removed app's repositories (cleanup.backups); the apps' namespaces,
    # the render's and those of backups.apps.volumes, are never a removed
    # app's, nor (with Kubernetes) the cluster's.
    removed = { inherit (userVars.cleanup.backups) delete afterDays; };
    inUseNamespaces =
      config.nixlab.renderedNamespaces ++ map (v: lib.head (lib.splitString "/" v)) b.apps.volumes;
    liveNamespaces = derived.kube;
    etcdFolder = if etcd != null then "${etcd.bucket}/${etcd.folder}" else null;
    k3sFlags = config.services.k3s.extraFlags;
    inherit (config.services.k3s) tokenFile;
  };
in
{
  options.nixlab.backupTools = lib.mkOption {
    type = lib.types.attrsOf lib.types.package;
    internal = true;
    readOnly = true;
    description = "The master's backup commands (restoreEtcd: nixlab restore-etcd).";
  };

  config = lib.mkMerge [
    { nixlab.backupTools = lib.optionalAttrs etcdHere { inherit (tools) restoreEtcd; }; }

    (lib.mkIf (etcdHere || maintenanceHere) {
      sops.secrets = {
        nixlab-backup-key-id = keySecret "backup_prune_s3_access_key_id" "AWS_ACCESS_KEY_ID";
        nixlab-backup-key-secret = keySecret "backup_prune_s3_secret_access_key" "AWS_SECRET_ACCESS_KEY";
      };
      sops.templates."nixlab-backup-s3.env".content = ''
        AWS_ACCESS_KEY_ID=${config.sops.placeholder.nixlab-backup-key-id}
        AWS_SECRET_ACCESS_KEY=${config.sops.placeholder.nixlab-backup-key-secret}
      '';
    })

    # k3s reads every file in config.yaml.d: these settings come on top of its
    # flags (cluster/k3s.nix). Every master snapshots its own etcd (each
    # under its node name), keeping its last `retain` in the bucket. The
    # file is linked there when k3s starts, not by sops-nix: /etc/rancher is
    # kept in /persist (impermanence), bind-mounted after the activation
    # that renders secrets, so a link made then would be hidden. (The
    # rendered file stays in /run, off the disk; the link goes when the
    # snapshots are turned off.)
    (lib.mkIf config.services.k3s.enable {
      # lib.mkOrder (config.nixlab.order.cluster + 2): explicit merge order
      # (lib/helpers/order.nix, given as a config option: lib/build/mk-nixlab.nix)
      # for systemd.services.k3s.preStart, written from this file and
      # cluster/k3s.nix; this one runs second.
      systemd.services.k3s.preStart = lib.mkOrder (config.nixlab.order.cluster + 2) (
        if etcdHere then
          ''
            mkdir -p /etc/rancher/k3s/config.yaml.d
            ln -sfn ${config.sops.templates."k3s-etcd-s3.yaml".path} ${etcdConfigFile}
          ''
        else
          ''
            rm -f ${etcdConfigFile}
          ''
      );
    })
    (lib.mkIf etcdHere {
      sops.templates."k3s-etcd-s3.yaml" = {
        restartUnits = [ "k3s.service" ];
        content = ''
          etcd-snapshot-schedule-cron: ${builtins.toJSON etcd.schedule}
          etcd-s3: true
          etcd-s3-bucket: ${builtins.toJSON etcd.bucket}
          etcd-s3-region: ${builtins.toJSON etcd.region}
          etcd-s3-folder: ${builtins.toJSON etcd.folder}
          etcd-s3-retention: ${toString etcd.retain}
        ''
        + lib.optionalString (etcd.endpoint != "") ''
          etcd-s3-endpoint: ${builtins.toJSON etcd.endpoint}
        ''
        + lib.optionalString etcd.insecure ''
          etcd-s3-insecure: true
        ''
        + ''
          etcd-s3-access-key: "${config.sops.placeholder.nixlab-backup-key-id}"
          etcd-s3-secret-key: "${config.sops.placeholder.nixlab-backup-key-secret}"
        '';
      };
    })

    (lib.mkIf etcdMetricsHere {
      systemd.services.nixlab-etcd-snapshot-metrics = {
        description = "nixlab: how old the newest off-site etcd snapshot is";
        after = [ "network-online.target" ];
        wants = [ "network-online.target" ];
        serviceConfig = {
          Type = "oneshot";
          ExecStart = lib.getExe tools.etcdMetrics;
          # One listing: a hung connection mustn't hold the timer.
          TimeoutStartSec = "10min";
        };
      };
      systemd.timers.nixlab-etcd-snapshot-metrics = {
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnBootSec = "10min";
          OnUnitActiveSec = "1h";
        };
      };
    })

    (lib.mkIf maintenanceHere {
      sops.secrets.nixlab-backup-restic-password = lib.mkIf resticHere {
        sopsFile = secretsDir + "/_shared/backup-credentials.yaml";
        format = "yaml";
        key = "stringData/RESTIC_PASSWORD";
      };
      environment.systemPackages = [ tools.maintenance ];
      systemd.services.nixlab-backup-maintenance = {
        description = "nixlab: check the backups${lib.optionalString b.appendOnly ", and prune them"}";
        after = [ "network-online.target" ];
        wants = [ "network-online.target" ];
        serviceConfig = {
          Type = "oneshot";
          ExecStart = lib.getExe tools.maintenance;
          # restic check (and prune) of every repository, the off-site
          # mirror: hours, but never a hung connection's forever (the next
          # day's run carries on).
          TimeoutStartSec = "12h";
          CacheDirectory = "nixlab-backup-maintenance";
          PrivateTmp = true;
          Nice = 10;
          IOSchedulingClass = "idle";
        };
      };
      systemd.timers.nixlab-backup-maintenance = {
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnCalendar = b.maintenance.schedule;
          Persistent = true;
          RandomizedDelaySec = "15min";
        };
      };
    })
  ];
}
