# Shared let-bindings for the native apps module's parts (sibling files in
# this directory): each imports this with the same special args it gets, and
# takes from the result what it needs. Keeps every part's state (the apps
# running here, their units, paths, backups, handover) computed once, the
# same way, instead of re-derived per file.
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

rec {
  mine = lib.filter (a: a.node == hostname) (lib.attrValues nixidyEnv.config.nixlab.nativeApps);
  containerApps = lib.filter (a: a.nixos == null) mine;

  # A container app's data on the node: /var/lib/nixlab/<app>/<path as name>.
  dataDir =
    a: path:
    "/var/lib/nixlab/${a.name}/${lib.replaceStrings [ "/" ] [ "-" ] (lib.removePrefix "/" path)}";
  # A Compose app's named volumes, each a directory shared by the services
  # that mount it.
  volumeDir = a: source: "/var/lib/nixlab/${a.name}/${source}";
  # Mounted where a service has it (read-only: mode = "ro").
  volumeOf =
    a: v: "${volumeDir a v.source}:${v.target}" + lib.optionalString ((v.mode or "") == "ro") ":ro";
  composeVolumes =
    a:
    lib.unique (
      map (v: v.source) (a.volumes ++ lib.concatMap (c: c.volumes) (lib.attrValues a.sidecars))
    );
  statePaths =
    a:
    if a.nixos == null then
      map (dataDir a) a.state ++ map (volumeDir a) (composeVolumes a)
    else
      map (persisted a) a.state;

  # A service with DynamicUser keeps /var/lib/<dir> in /var/lib/private/<dir>:
  # that's what to keep (lib/native-state.nix).
  # Read from the app's NixOS module evaluated on its own (this node's
  # merged systemd.services would depend on the persistence below), once
  # per app, here.
  moduleServices = lib.listToAttrs (
    map (
      a:
      lib.nameValuePair a.name (
        nixlab.nativeState.servicesOf {
          inherit pkgs;
          module = a.nixos;
          inherit (config.system) stateVersion;
        }
      )
    ) (lib.filter (a: a.nixos != null) mine)
  );
  dynamicStateDirsOf = lib.mapAttrs (_: nixlab.nativeState.dynamicStateDirs) moduleServices;
  persisted = a: nixlab.nativeState.persisted dynamicStateDirsOf.${a.name};

  # Apps whose data is on the NAS (stateOn = "nas"): each state path is an
  # NFS mount of /<pool>/apps/<app>/<path as name> from the NAS node.
  onNas = a: a.stateOn == "nas";
  local = lib.filter (a: !(onNas a)) mine;
  nasCfg = userVars.nas;
  nasAddress = (nixlab.nodes.byRef userVars (nasCfg.node or null)).address or "";
  nasPath =
    a: path:
    "/${nasCfg.pool.name}/apps/${a.name}/${
      lib.replaceStrings [ "/" ] [ "-" ] (lib.removePrefix "/" path)
    }";
  unitName = a: lib.removeSuffix ".service" (unitOf a);

  # Every node's fixed address (nodes without one can't be listed).
  nodeAddresses = lib.unique (lib.catAttrs "address" (lib.attrValues userVars.nodes));

  # Without Kubernetes, the gateway's node (gateway.node, default the first
  # master): its address, or null.
  gatewayAddress = derived.core.gateway.address;
  thisAddress = (nixlab.nodes.byHostname userVars hostname).address or null;

  b = derived.backups;
  backups = b.apps.enable && b.appsRepository != null && secretsDir != null;
  # The shared backup credentials (secrets/k8s/_shared/backup-credentials.yaml).
  creds = secretsDir + "/_shared/backup-credentials.yaml";

  # backups.apps.schedule (cron, in UTC as VolSync reads it) as a systemd
  # calendar, in UTC too; a cron it can't express stops the evaluation.
  onCalendar = nixlab.cron.toCalendar "backups.apps.schedule (native apps' backups)" b.apps.schedule;

  # The systemd unit that runs it: Podman's, or (a NixOS module) the unit
  # named like the app, else the first service with its state directory.
  unitOf =
    a:
    if a.nixos == null then
      "podman-${a.name}.service"
    else
      nixlab.nativeState.unitOf {
        inherit (a) name state unit;
        services = moduleServices.${a.name};
      };

  # What a backup stops: the app's unit, and a Compose app's other services
  # (they stop with it, but don't start with it).
  unitsOf =
    a:
    [ (unitOf a) ]
    ++ lib.optionals (a.nixos == null) (
      map (svc: "podman-${a.name}-${svc}.service") (lib.attrNames a.sidecars)
    );

  # Every unit to gate before the app's takeover restores its data
  # (modules/nixos/native/apps/handover.nix): a Podman app's one unit, or
  # (a NixOS module) unitOf's plus every other service that owns one of
  # its state paths too, plus a.handoverUnits (lib/native-state.nix
  # handoverUnitsOf: what the derivation can't find on its own).
  handoverUnitsOf =
    a:
    if a.nixos == null then
      lib.unique (
        [ (unitOf a) ] ++ map (u: if lib.hasSuffix ".service" u then u else "${u}.service") a.handoverUnits
      )
    else
      nixlab.nativeState.handoverUnitsOf {
        inherit (a)
          name
          state
          unit
          handoverUnits
          ;
        services = moduleServices.${a.name};
      };

  # A NixOS-module app's env and secretEnv go to its unit (unitOf), when its
  # module has one it can be: named like the app, or with its state.
  withEnv = lib.filter (a: a.nixos != null && (a.env != { } || a.secretEnv != { })) mine;
  unitKnown = a: moduleServices.${a.name} ? ${unitName a};

  # The runtime switch (modules/apps/handover, modules/apps/handover/app.nix).
  h = nixlab.handover;
  handovers = nixidyEnv.config.nixlab.handovers or { };
  pathAsName = p: lib.replaceStrings [ "/" ] [ "-" ] (lib.removePrefix "/" p);
  # Each app path's repository: its volume's (repos), else named after the
  # path.
  repoOf =
    a: path:
    a.repos.${path} or (h.repoOf {
      inherit (a) namespace name;
      volume = h.pathName path;
    });
  # A Compose app's named volume's: its claim's ("<app>-<volume>").
  volumeRepoOf =
    a: source:
    h.repoOf {
      inherit (a) namespace name;
      volume = source;
    };
  # A handed-over volume as the script takes it (modules/apps/handover
  # script): its data directory here (dirOf its native path, its subPath
  # in it), what its snapshot leaves out (here: on the way to Kubernetes),
  # whether it's converted, its volume's name (the hooks' VOLUME_<NAME>),
  # and whether it's native only (local: never snapshotted, its content
  # carried by the app's hooks).
  handoverPath = e: dirOf: p: {
    dir = h.under (dirOf p.native) p.subPath.native;
    inherit (p) repo convert volume;
    local = !(h.onKube p);
    # A conversion's own exclusions (on the way to Kubernetes): never for a
    # native app moved to another native node (e.runtime == "native"), the
    # same form on both ends, nothing to convert.
    exclude =
      p.exclude
      ++
        lib.optionals (p.convert && e.runtime == "kubernetes")
          (h.convertFor e.convert (h.pairOn "native" true e.kubeForm)).exclude;
  };
  # A conversion's tools, and its hooks', natively.
  convertPackages =
    e:
    lib.optionals (e.convert != null) ((e.convert.packages or (_: [ ])) pkgs)
    ++ lib.optionals ((e.hooks or null) != null) ((e.hooks.packages or (_: [ ])) pkgs);
  # Its hooks natively (modules/apps/handover hooksOn).
  nativeHooksOf = e: h.hooksOn "native" (e.hooks or null);
  # The apps running here whose data is handed over to them (their takeover
  # runs before them).
  takeovers = lib.filter (a: backups && (handovers.${a.name}.runtime or null) == "native") mine;
  # The apps now on Kubernetes whose native side is here: their node, or
  # (data on the NAS) the NAS node, which has it locally.
  nasNode = (nixlab.nodes.byRef userVars (nasCfg.node or null)).hostname or null;
  # Where a retiree's data now goes (modules/apps/handover script.nix's
  # `handTo`): the switch to Kubernetes (its native place still this node,
  # or the NAS node, which has it locally), or a native app moved to
  # another native node - not the NAS (the same NFS data, wherever it's
  # mounted, isn't a move: nothing to hand over). Null: not a retiree here.
  handToOf =
    e:
    if e.runtime == "kubernetes" then
      (
        if (if e.stateOn == "nas" then nasNode == hostname else e.node == hostname) then
          "kubernetes"
        else
          null
      )
    else if e.stateOn != "nas" && e.node != hostname then
      e.node
    else
      null;
  retirees = lib.filter (e: e.handTo != null) (
    map (e: e // { handTo = handToOf e; }) (lib.filter (e: backups) (lib.attrValues handovers))
  );
  # Their NixOS modules' services (DynamicUser state is under
  # /var/lib/private), evaluated once each.
  retireeServices = lib.listToAttrs (
    map (
      e:
      lib.nameValuePair e.name (
        nixlab.nativeState.servicesOf {
          inherit pkgs;
          module = e.nixos;
          inherit (config.system) stateVersion;
        }
      )
    ) (lib.filter (e: e.nixos != null && e.stateOn != "nas") retirees)
  );
  # Where a retiree's path is kept here: on the NAS's pool, or in /persist
  # (the root is wiped at boot: once the app is gone from this node, only
  # /persist has it).
  retireDir =
    e: path:
    if e.stateOn == "nas" then
      "/${nasCfg.pool.name}/apps/${e.name}/${pathAsName path}"
    else if e.nixos != null then
      "/persist${
        nixlab.nativeState.persisted (nixlab.nativeState.dynamicStateDirs retireeServices.${e.name}) path
      }"
    else
      "/persist/var/lib/nixlab/${e.name}/${pathAsName path}";
  # Who a restored path is given to: a service with it as its
  # StateDirectory= gets it from systemd (recursively, a DynamicUser's
  # too), else its User=; a container's uid.
  takeoverOwner =
    a: path:
    let
      svc = moduleServices.${a.name}.${unitName a}.serviceConfig or { };
      stateDirs = lib.toList (svc.StateDirectory or [ ]);
    in
    if a.nixos == null then
      lib.optionalString (a.owner != null) "${toString a.owner}:${toString a.owner}"
    else if lib.elem (lib.removePrefix "/var/lib/" path) stateDirs then
      "systemd"
    else if (svc.User or null) != null then
      "${svc.User}:"
    else
      "";
  # (A unit's script, not a package: the tests read it. The same script
  # is shellchecked in tests/unit/handover.nix.)
  handoverScript =
    args:
    h.script (
      {
        side = "native";
        inherit (b.appsRepository) base;
        metricsDir = lib.optionalString derived.monitoring.enable "/var/lib/nixlab-metrics";
        statusDir = "/run/nixlab/handover";
      }
      // args
    );
  # restic's settings for the unit: the shared password and S3 keys.
  resticService = {
    EnvironmentFile = config.sops.templates."native-restic-s3.env".path;
    Environment = [
      "RESTIC_PASSWORD_FILE=${config.sops.secrets.native-restic-password.path}"
      "RESTIC_CACHE_DIR=/var/cache/nixlab-restic"
    ];
    CacheDirectory = "nixlab-restic";
  };
  # The apps backed up here, each path with its repository (not their
  # noBackup paths: e.g. a database backed up as its dumps).
  backedUp = lib.filter (a: backupPaths a != [ ]) local;
  backupPaths =
    a:
    let
      kept = lib.subtractLists a.noBackup a.state;
    in
    if a.nixos == null then
      map (p: {
        dir = dataDir a p;
        repo = repoOf a p;
      }) kept
      ++ map (v: {
        dir = volumeDir a v;
        repo = volumeRepoOf a v;
      }) (composeVolumes a)
    else
      map (p: {
        dir = persisted a p;
        repo = repoOf a p;
      }) kept;
  pruneArgs = lib.optionals (!b.appendOnly) (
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
    ]
  );
  # One app's backup: the app stopped (so its files are copied at rest: a
  # database's too; only units that were running start again), each path
  # into its repository with its contents at the snapshot's root (as
  # VolSync's: either runtime restores it), and (without
  # backups.appendOnly: the master prunes then, with its own key:
  # nixos/cluster/backup-safety.nix) its old backups pruned.
  backupScript = a: ''
    stopped=()
    units=(${lib.escapeShellArgs (unitsOf a)})
    for u in "''${units[@]}"; do
      if systemctl is-active --quiet "$u"; then
        stopped+=("$u")
        systemctl stop "$u"
      fi
    done
    restart() { if [[ ''${#stopped[@]} -gt 0 ]]; then systemctl start --no-block "''${stopped[@]}" || true; fi; }
    trap restart EXIT
    ok=1
    while IFS='|' read -r dir repo; do
      [[ -n "$dir" && -d "$dir" ]] || continue
      r=${lib.escapeShellArg b.appsRepository.base}/$repo
      if ! restic -r "$r" cat config >/dev/null 2>&1 </dev/null; then restic -r "$r" init </dev/null || { ok=0; continue; }; fi
      (cd "$dir" && restic -r "$r" backup --host volsync --tag nixlab-backup . </dev/null) || { ok=0; continue; }
      ${lib.optionalString (pruneArgs != [ ]) ''
        restic -r "$r" forget --prune ${lib.escapeShellArgs pruneArgs} </dev/null || ok=0
      ''}
    done <<'EOF'
    ${lib.concatMapStrings (p: "${p.dir}|${p.repo}\n") (backupPaths a)}EOF
    [[ $ok == 1 ]]
  '';
  # restic for one path's repository by hand (snapshots, restore, ...):
  # restic-nixlab-<app>-<path as name> <restic arguments>.
  resticWrappers = lib.concatMap (
    a:
    map (
      p:
      pkgs.writeShellApplication {
        name = "restic-nixlab-${lib.removePrefix "${a.namespace}-" p.repo}";
        runtimeInputs = [ pkgs.restic ];
        text = ''
          set -a
          # shellcheck disable=SC1091
          . ${config.sops.templates."native-restic-s3.env".path}
          set +a
          export RESTIC_PASSWORD_FILE=${config.sops.secrets.native-restic-password.path}
          exec restic -r ${lib.escapeShellArg "${b.appsRepository.base}/${p.repo}"} "$@"
        '';
      }
    ) (backupPaths a)
  ) backedUp;
  # One app's restore (nixlab restore <app> from your machine runs it here):
  # the app stopped, each backed-up path emptied and filled from its latest
  # snapshot (or the last one before --as-of), owned as its takeover would
  # be, the app started again.
  restorePaths =
    a:
    let
      kept = lib.subtractLists a.noBackup a.state;
    in
    map (p: {
      inherit p;
      dir = if a.nixos == null then dataDir a p else persisted a p;
      repo = repoOf a p;
      owner = takeoverOwner a p;
    }) kept
    ++ lib.optionals (a.nixos == null) (
      map (v: {
        p = v;
        dir = volumeDir a v;
        repo = volumeRepoOf a v;
        owner = "";
      }) (composeVolumes a)
    );
  restoreApp = pkgs.writeShellApplication {
    name = "nixlab-restore-app";
    runtimeInputs = with pkgs; [
      restic
      jq
      coreutils
      findutils
      systemd
    ];
    text = ''
      usage() { echo "usage: nixlab-restore-app <app> [--as-of <time>] [--path <state path>]" >&2; exit 2; }
      app=''${1:-}; [[ -n "$app" ]] || usage; shift
      asOf="" only=""
      while [[ $# -gt 0 ]]; do
        case "$1" in
          --as-of) asOf=''${2:-}; [[ -n "$asOf" ]] || usage; shift 2 ;;
          --path) only=''${2:-}; [[ -n "$only" ]] || usage; shift 2 ;;
          *) usage ;;
        esac
      done
      cutoff=""; [[ -z "$asOf" ]] || cutoff=$(date -d "$asOf" +%s)
      set -a
      # shellcheck disable=SC1091
      . ${config.sops.templates."native-restic-s3.env".path}
      set +a
      export RESTIC_PASSWORD_FILE=${config.sops.secrets.native-restic-password.path} RESTIC_CACHE_DIR=/var/cache/nixlab-restic
      case "$app" in
        ${lib.concatMapStrings (a: ''
          ${lib.escapeShellArg a.name})
            units=(${lib.escapeShellArgs (unitsOf a)})
            paths=${
              lib.escapeShellArg (
                lib.concatMapStrings (p: "${p.p}|${p.dir}|${p.repo}|${p.owner}\n") (restorePaths a)
              )
            } ;;
        '') backedUp}
        *) echo "$app isn't a native app backed up on this node." >&2; exit 2 ;;
      esac
      # Each path's snapshot first: nothing is touched if one is missing.
      plan=()
      while IFS='|' read -r path dir repo owner; do
        [[ -n "$dir" ]] || continue
        [[ -z "$only" || "$only" == "$path" ]] || continue
        r=${lib.escapeShellArg b.appsRepository.base}/$repo
        id=""
        while read -r sid time; do
          if [[ -z "$cutoff" ]] || (( $(date -d "$time" +%s) <= cutoff )); then id=$sid; fi
        done < <(restic -r "$r" snapshots --json --tag nixlab-backup </dev/null | jq -r 'sort_by(.time)[] | "\(.short_id) \(.time)"')
        [[ -n "$id" ]] || { echo "$app: no backup of $dir''${asOf:+ before $asOf} ($r)" >&2; exit 1; }
        plan+=("$dir|$r|$owner|$id")
      done <<<"$(printf "%b" "$paths")"
      [[ ''${#plan[@]} -gt 0 ]] || { echo "$app has no backed-up path ''${only:-at all}." >&2; exit 2; }
      stopped=()
      for u in "''${units[@]}"; do
        if systemctl is-active --quiet "$u"; then stopped+=("$u"); systemctl stop "$u"; fi
      done
      restart() { if [[ ''${#stopped[@]} -gt 0 ]]; then systemctl start --no-block "''${stopped[@]}" || true; fi; }
      trap restart EXIT
      for p in "''${plan[@]}"; do
        IFS='|' read -r dir r owner id <<<"$p"
        echo "restoring $dir from snapshot $id ..."
        mkdir -p "$dir"
        find "$dir" -mindepth 1 -delete
        restic -r "$r" restore "$id" --target "$dir" </dev/null
        case $owner in
          "") ;;
          systemd) chown 0:0 "$dir" ;;
          *) chown -R "$owner" "$dir" ;;
        esac
      done
      echo "restored $app; starting it again"
    '';
  };
  needsCreds = backups && (backedUp != [ ] || takeovers != [ ] || retirees != [ ]);

  # sops-nix secret names for an app's Secret keys, and backup keys.
  secretName = a: var: "native-${a.name}-${var}";
  secretFile = ns: secret: secretsDir + "/${ns}/${secret}.yaml";
}
