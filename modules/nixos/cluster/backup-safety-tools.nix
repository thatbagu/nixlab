# The master's backup scripts (cluster/backup-safety.nix, docs/backups.md):
#   maintenance   every restic repository under <target>/volsync/: with
#                 backups.appendOnly pruned (forget --prune, the retention of
#                 backups.apps.retain), then counted and checked (restic
#                 check); with an off-site copy and appendOnly, the store's
#                 deletions mirrored; what's off-site counted. Metrics for
#                 node-exporter (nixlab_backup_*).
#   etcdMetrics   the newest of k3s' etcd snapshots in S3, and how many
#                 (nixlab_etcd_snapshot_offsite_*).
#   restoreEtcd   nixlab restore-etcd [<snapshot>] [--yes]: the control plane
#                 back from one of them (k3s --cluster-reset).
# The S3 keys come from envFile (AWS_ACCESS_KEY_ID, AWS_SECRET_ACCESS_KEY),
# rclone's remote "backup" from the environment set here.
{
  pkgs,
  lib,
  # The S3 bucket: { root = "<bucket>/<path>"; region; endpoint; } ("": AWS).
  s3,
  envFile,
  # restic's password file, and its repositories' base (s3:<host>/<root>/volsync);
  # null: no per-app backups.
  resticPasswordFile ? null,
  reposBase ? null,
  # backups.appendOnly: this key prunes; retention as restic forget's options.
  appendOnly ? false,
  forgetArgs ? [ ],
  # The off-site copy: { server; path; dest = "<bucket>/<path>"; }, or null.
  offsite ? null,
  # backups.immutable.days: what rclone uploads is locked that long.
  lockDays ? 0,
  # <bucket>/<folder> of k3s' etcd snapshots, or null.
  etcdFolder ? null,
  # restore-etcd: k3s' server flags, and its token file.
  k3sFlags ? "",
  tokenFile ? "",
  # A removed app's repositories (cleanup.backups: { delete; afterDays; }),
  # or null: not looked for. Those of a namespace in inUseNamespaces (the
  # render's), or the cluster's (liveNamespaces: Kubernetes runs here), are
  # never a removed app's.
  removed ? null,
  inUseNamespaces ? [ ],
  liveNamespaces ? false,
  # (tests: stand-ins)
  kubectl ? pkgs.kubectl,
  rclone ? pkgs.rclone,
  restic ? pkgs.restic,
  k3s ? pkgs.k3s,
}:

let
  setup = ''
    set -a
    # shellcheck disable=SC1091
    . ${lib.escapeShellArg envFile}
    set +a
    export RCLONE_CONFIG_BACKUP_TYPE=s3
    export RCLONE_CONFIG_BACKUP_PROVIDER=${if s3.endpoint == "" then "AWS" else "Other"}
    export RCLONE_CONFIG_BACKUP_ENV_AUTH=true
    export RCLONE_CONFIG_BACKUP_REGION=${lib.escapeShellArg s3.region}
    export RCLONE_CONFIG_BACKUP_ENDPOINT=${lib.escapeShellArg s3.endpoint}
    # A connection that won't open, or stalls: given up on (restic's own
    # requests: retried after --stuck-request-timeout, 5 minutes).
    export RCLONE_CONTIMEOUT=1m RCLONE_TIMEOUT=5m
    export AWS_DEFAULT_REGION=${lib.escapeShellArg s3.region}
    ${lib.optionalString (lockDays > 0) ''
      export RCLONE_S3_OBJECT_LOCK_MODE=GOVERNANCE
      export RCLONE_S3_OBJECT_LOCK_RETAIN_UNTIL_DATE=${toString lockDays}d
    ''}
    metrics=''${NIXLAB_METRICS_DIR:-/var/lib/nixlab-metrics}
    mkdir -p "$metrics"
    # write <name>: stdin to $metrics/<name>.prom, at once.
    write() { cat > "$metrics/$1.prom.tmp" && mv "$metrics/$1.prom.tmp" "$metrics/$1.prom"; }
  '';
in
{
  maintenance = pkgs.writeShellApplication {
    name = "nixlab-backup-maintenance";
    runtimeInputs = [
      rclone
      restic
      kubectl
      pkgs.jq
      pkgs.coreutils
      pkgs.findutils
      pkgs.util-linux
      pkgs.nfs-utils
    ];
    text = ''
      ${setup}
      ok=1
      snapshots=() checked=() pruned=() offsite=() removed=()
      ${lib.optionalString (reposBase != null) ''
        export RESTIC_PASSWORD_FILE=${lib.escapeShellArg resticPasswordFile}
        export RESTIC_CACHE_DIR=''${RESTIC_CACHE_DIR:-/var/cache/nixlab-backup-maintenance}
        ${lib.optionalString (removed != null) ''
          # A removed app's repository (<namespace>-<claim>): no namespace
          # the render or the cluster has is its; a marker (a dot) never is.
          inuse=${lib.escapeShellArg (builtins.toJSON inUseNamespaces)}
          ${lib.optionalString liveNamespaces ''
            export KUBECONFIG=''${KUBECONFIG:-/etc/rancher/k3s/k3s.yaml}
            if live=$(kubectl get namespaces -o jsonpath='{.items[*].metadata.name}'); then
              inuse=$(jq -nc --argjson a "$inuse" --arg l "$live" '$a + ($l | split(" "))')
            else
              echo "can't list the cluster's namespaces: no repository counts as a removed app's this time" >&2
              inuse=null
            fi
          ''}
          gone() {
            [[ "$inuse" != null && "$1" != *.* ]] \
              && jq -e --arg r "$1" 'all(.[]; . as $n | $r | startswith($n + "-") | not)' <<<"$inuse" >/dev/null
          }
          now=$(date +%s)
        ''}
        if repos=$(rclone lsf --dirs-only ${lib.escapeShellArg "backup:${s3.root}/volsync/"}); then
          for r in $repos; do
            r=''${r%/}
            repo=${lib.escapeShellArg reposBase}/$r
            echo "== $r"
            ${lib.optionalString (removed != null) ''
              if gone "$r" && snaps=$(restic -r "$repo" --no-lock snapshots --json); then
                newest=$(jq -r 'map(.time) | max // empty' <<<"$snaps")
                # (A time it can't read: as if it were now.)
                newest=$(if [[ -n "$newest" ]]; then date -d "$newest" +%s 2>/dev/null || echo "$now"; else echo 0; fi)
                if ((now - newest >= ${toString (removed.afterDays * 86400)})); then
                  ${
                    if !removed.delete then
                      ":"
                    else if lockDays > 0 then
                      ''echo "$r: a removed app's backups, kept: backups.immutable (Object Lock) forbids deleting them"''
                    else
                      ''
                        if rclone purge ${lib.escapeShellArg "backup:${s3.root}/volsync/"}"$r"; then
                          echo "$r: deleted: a removed app's backups, the newest from $(date -ud "@$newest" +%FT%TZ)"
                          continue
                        fi
                        echo "$r: a removed app's backups couldn't be deleted (a key that can't delete, or Object Lock?): kept" >&2
                      ''
                  }
                  removed+=("nixlab_removed_app_repository_seconds{repository=\"$r\"} $newest")
                fi
              fi
            ''}
            ${lib.optionalString appendOnly ''
              # The cluster's key can't delete: old backups go from here.
              if restic -r "$repo" --retry-lock 1h forget --prune ${lib.escapeShellArgs forgetArgs}; then
                pruned+=("nixlab_backup_repository_prune_success{repository=\"$r\"} 1")
              else
                pruned+=("nixlab_backup_repository_prune_success{repository=\"$r\"} 0"); ok=0
              fi
            ''}
            if n=$(restic -r "$repo" --no-lock snapshots --json | jq length); then
              snapshots+=("nixlab_backup_repository_snapshots{repository=\"$r\"} $n")
            else
              ok=0
            fi
            if restic -r "$repo" --retry-lock 1h check; then
              checked+=("nixlab_backup_repository_check_success{repository=\"$r\"} 1")
            else
              checked+=("nixlab_backup_repository_check_success{repository=\"$r\"} 0"); ok=0
            fi
          done
        else
          echo "can't list the repositories in ${s3.root}/volsync/" >&2; ok=0
        fi
      ''}
      ${lib.optionalString (offsite != null) ''
        dest=${lib.escapeShellArg "backup:${offsite.dest}"}
        ${lib.optionalString appendOnly ''
          # The off-site copy only adds (its key can't delete): what
          # Longhorn's retention deleted from the store goes here. Never from
          # a store that looks empty (not mounted, a wiped NAS): that would
          # delete the whole copy.
          store=$(mktemp -d)
          if mount.nfs ${lib.escapeShellArg "${offsite.server}:${offsite.path}"} "$store" -o ro,soft; then
            if [[ -z "$(find "$store" -mindepth 1 -type f -print -quit)" ]]; then
              echo "the backup store is empty: not mirroring its deletions off-site" >&2; ok=0
            elif ! rclone sync "$store" "$dest" --fast-list --transfers=4 --stats-one-line -v; then
              ok=0
            fi
            umount "$store" || true
          else
            echo "can't mount the backup store ${offsite.server}:${offsite.path}" >&2; ok=0
          fi
          rmdir "$store" || true
        ''}
        if size=$(rclone size --json "$dest"); then
          offsite+=("nixlab_backup_offsite_objects $(jq .count <<<"$size")")
          offsite+=("nixlab_backup_offsite_bytes $(jq .bytes <<<"$size")")
        else
          ok=0
        fi
      ''}
      {
        for line in "''${snapshots[@]}" "''${checked[@]}" "''${pruned[@]}" "''${removed[@]}" "''${offsite[@]}"; do
          echo "$line"
        done
        echo "nixlab_backup_maintenance_success $ok"
        echo "nixlab_backup_maintenance_last_run_timestamp_seconds $(date +%s)"
      } | write backup-maintenance
      [[ $ok == 1 ]]
    '';
  };

  etcdMetrics = pkgs.writeShellApplication {
    name = "nixlab-etcd-snapshot-metrics";
    runtimeInputs = [
      rclone
      pkgs.coreutils
      pkgs.gnugrep
    ];
    text = ''
      ${setup}
      # The snapshots (not .metadata/), by upload time.
      if list=$(rclone lsf --files-only --format t --time-format unix ${lib.escapeShellArg "backup:${etcdFolder}/"}); then
        n=$(grep -c . <<<"$list" || true)
        {
          echo "nixlab_etcd_snapshot_offsite_list_success 1"
          echo "nixlab_etcd_snapshot_offsite_count $n"
          if [[ $n -gt 0 ]]; then
            echo "nixlab_etcd_snapshot_offsite_last_timestamp_seconds $(sort -n <<<"$list" | tail -n 1)"
          fi
        } | write etcd-snapshots
      else
        echo "nixlab_etcd_snapshot_offsite_list_success 0" | write etcd-snapshots
        exit 1
      fi
    '';
  };

  restoreEtcd = pkgs.writeShellApplication {
    name = "nixlab-restore-etcd";
    runtimeInputs = [
      rclone
      k3s
      pkgs.coreutils
      pkgs.gnugrep
      pkgs.gnused
      pkgs.systemd
    ];
    text = ''
      usage() { echo "usage: nixlab restore-etcd [<snapshot>] [--yes]" >&2; exit 2; }
      yes=0 snap=""
      for a in "$@"; do
        case "$a" in
          --yes) yes=1 ;;
          -*) usage ;;
          *) [[ -z "$snap" ]] || usage; snap=$a ;;
        esac
      done
      [[ $(id -u) == 0 ]] || { echo "run it as root: sudo nixlab restore-etcd" >&2; exit 1; }
      ${setup}
      list=$(rclone lsf --files-only ${lib.escapeShellArg "backup:${etcdFolder}/"})
      [[ -n "$list" ]] || { echo "no etcd snapshots in ${etcdFolder}: k3s uploads them on its schedule; take one now on a master: sudo k3s etcd-snapshot save" >&2; exit 1; }
      # Names end in their UNIX time: <name>-<node>-<time>[.zip].
      if [[ -z "$snap" ]]; then
        snap=$(sed -E 's/^(.*-([0-9]+)(\.zip)?)$/\2 \1/' <<<"$list" | sort -n | tail -n 1 | cut -d' ' -f2)
      fi
      grep -qxF -- "$snap" <<<"$list" || { echo "no snapshot $snap in ${etcdFolder}; there are:" >&2; echo "$list" >&2; exit 1; }
      echo "This replaces the whole cluster state (every Kubernetes object) with $snap."
      echo "The volumes' data isn't touched. k3s stops meanwhile."
      if [[ $yes != 1 ]]; then
        read -r -p "Restore it? [y/N] " a </dev/tty
        [[ "$a" == [yY]* ]] || { echo "Nothing done."; exit 1; }
      fi
      read -ra flags <<<${lib.escapeShellArg k3sFlags}
      systemctl stop k3s
      rc=0
      # The etcd-s3 settings come from /etc/rancher/k3s/config.yaml.d/.
      k3s server "''${flags[@]}" --token-file ${lib.escapeShellArg tokenFile} \
        --cluster-reset --cluster-reset-restore-path="$snap" || rc=$?
      systemctl start k3s
      if [[ $rc != 0 ]]; then
        echo "k3s couldn't restore $snap (above); it started again as it was." >&2
        exit 1
      fi
      cat <<EOF
      Restored $snap; k3s is starting with it.
      With other masters: on each one, remove its old etcd data so it joins the
      restored cluster:
        sudo systemctl stop k3s && sudo rm -rf /var/lib/rancher/k3s/server/db && sudo systemctl start k3s
      Check: kubectl get nodes; then Argo CD or Flux syncs what changed since.
      EOF
    '';
  };
}
