# Native apps (nixlab.app runtime = "native", modules/k8s/native-apps.nix),
# on the node they're assigned to:
# - the app itself: its NixOS module, or its image under Podman (a systemd
#   unit), its port on the node, its data under /var/lib/nixlab/<app>;
# - its data kept across reboots (the root is wiped at boot) and, with
#   per-app backups on, restic into the same S3 target as Kubernetes apps'
#   volumes, in the same repositories: one per state path, named after its
#   volume on Kubernetes (<repo>/<namespace>-<app>-<path as name>, the
#   catalog's stateMap giving that path). The app stops while it's backed
#   up. Data on the NAS (stateOn = "nas") isn't: the NAS's snapshots keep it;
# - the runtime switch's node side (modules/apps/handover): for an app running
#   here, its takeover before it starts; for an app now on Kubernetes whose
#   native side is here (its node, or the NAS node), its retire step, while
#   its data is still here;
# - its Secrets: sops-nix reads the same secrets/k8s/ files the cluster gets.
# The gateway reaches it over the pod network, which the nodes trust, or
# from another node's address: the port is opened to the nodes only, not
# your LAN. (A container's published port is forwarded by Podman before the
# firewall's input rules see it: a forward rule below keeps it to the lab's
# own machines.)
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

  # A NixOS-module app's env and secretEnv go to its unit (unitOf), when its
  # module has one it can be: named like the app, or with its state.
  withEnv = lib.filter (a: a.nixos != null && (a.env != { } || a.secretEnv != { })) mine;
  unitKnown = a: moduleServices.${a.name} ? ${unitName a};

  # The runtime switch (modules/apps/handover, modules/apps/handover/app.nix).
  h = nixlab.handover;
  handovers = nixidyEnv.config.nixlab.handovers or { };
  pathAsName = p: lib.replaceStrings [ "/" ] [ "-" ] (lib.removePrefix "/" p);
  # Each app path's repository: named after its volume on Kubernetes.
  repoOf =
    a: path:
    h.repoOf {
      inherit (a) namespace name;
      path = a.stateMap.${path} or path;
    };
  # A Compose app's named volume's: its claim's ("<app>-<volume>").
  volumeRepoOf =
    a: source:
    h.repoOf {
      inherit (a) namespace name;
      path = source;
    };
  # The apps running here whose data is handed over to them (their takeover
  # runs before them).
  takeovers = lib.filter (a: backups && (handovers.${a.name}.runtime or null) == "native") mine;
  # The apps now on Kubernetes whose native side is here: their node, or
  # (data on the NAS) the NAS node, which has it locally.
  nasNode = (nixlab.nodes.byRef userVars (nasCfg.node or null)).hostname or null;
  retirees = lib.filter (
    e:
    backups
    && e.runtime == "kubernetes"
    && (if e.stateOn == "nas" then nasNode == hostname else e.node == hostname)
  ) (lib.attrValues handovers);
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
in
{
  # What's wrong with the native apps (modules/k8s/native-apps.nix), on
  # every node: its build would otherwise go ahead with, say, no firewall
  # rule for the gateway, or a NAS mount from nowhere.
  imports = [
    {
      assertions = [
        {
          assertion = nixidyEnv.config.nixlab.nativeAppErrors == [ ];
          message = "nixlab: please fix your native apps:\n${
            lib.concatMapStrings (e: "  - ${e}\n") nixidyEnv.config.nixlab.nativeAppErrors
          }";
        }
      ];
    }
  ];

  # (Native apps' own NixOS modules are added by mkNixlab: modulesFor.)
  config = lib.mkMerge [
    (lib.mkIf (mine != [ ]) (
      lib.mkMerge [
        {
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

          # Without Kubernetes the gateway is Caddy on its node (gateway.node):
          # an app on another node accepts its port from that address only.
          networking.firewall.extraCommands = lib.mkMerge [
            (lib.mkIf (!userVars.kubernetes.enable && gatewayAddress != null && gatewayAddress != thisAddress) (
              lib.concatMapStrings (a: ''
                iptables -A nixos-fw -p tcp -s ${gatewayAddress} --dport ${toString a.port} -j nixos-fw-accept
              '') (lib.filter (a: a.host != null) mine)
            ))
            # With Kubernetes, the gateway's pods reach a NixOS-module app's port:
            # from this node over the pod network (trusted), but from another
            # node masqueraded as that node's address, which the input rules
            # accept from the nodes' fixed addresses. (A node without one
            # can't be listed: give every node its address.) A container's
            # published port is FORWARD's (below).
            (lib.mkIf userVars.kubernetes.enable (
              lib.concatMapStrings (
                a:
                lib.concatMapStrings (addr: ''
                  iptables -A nixos-fw -p tcp -s ${addr} --dport ${toString a.port} -j nixos-fw-accept
                '') nodeAddresses
              ) (lib.filter (a: a.nixos != null) mine)
            ))
            # Podman forwards a container's published port (DNAT) on every address,
            # so its traffic goes through FORWARD, not nixos-fw's INPUT rules: from
            # anywhere but the lab's own machines (the nodes, the pod network,
            # localhost), connections to it are dropped there. Every jump to the
            # chain goes first, whatever its port (an app moved or removed, the
            # last container app included), so a run cleans up after an older one.
            (lib.mkAfter (
              lib.concatMapStrings
                (t: ''
                  ${t} -w -S FORWARD \
                    | sed -n 's/^-A \(.* -j nixlab-native\)$/-D \1/p' \
                    | while read -r rule; do ${t} -w $rule || true; done
                '')
                [
                  "iptables"
                  "ip6tables"
                ]
              + lib.optionalString (containerApps == [ ]) ''
                iptables -w -F nixlab-native 2>/dev/null && iptables -w -X nixlab-native 2>/dev/null || true
                ip6tables -w -F nixlab-native 2>/dev/null && ip6tables -w -X nixlab-native 2>/dev/null || true
              ''
              + lib.optionalString (containerApps != [ ]) ''
                iptables -N nixlab-native 2>/dev/null || iptables -F nixlab-native
                ip6tables -N nixlab-native 2>/dev/null || ip6tables -F nixlab-native
                iptables -A nixlab-native -s 127.0.0.0/8 -j RETURN
                ${lib.optionalString userVars.kubernetes.enable "iptables -A nixlab-native -s ${derived.gateway.podCidr} -j RETURN"}
                ${lib.concatMapStrings (addr: "iptables -A nixlab-native -s ${addr} -j RETURN\n") nodeAddresses}
                iptables -A nixlab-native -j DROP
                ip6tables -A nixlab-native -s ::1 -j RETURN
                ip6tables -A nixlab-native -j DROP
                ${lib.concatMapStrings (a: ''
                  iptables -I FORWARD -p tcp -m conntrack --ctstate DNAT --ctdir ORIGINAL --ctorigdstport ${toString a.port} -j nixlab-native
                  ip6tables -I FORWARD -p tcp -m conntrack --ctstate DNAT --ctdir ORIGINAL --ctorigdstport ${toString a.port} -j nixlab-native
                '') containerApps}
              ''
            ))
          ];

          # Kept across reboots.
          environment.persistence."/persist".directories = lib.concatMap statePaths local;

          # Data on the NAS: NFS mounts the app's unit pulls in (systemd units, not
          # fileSystems, which VM tests replace). They wait up to 10 minutes for
          # the NAS (e.g. both booting after a power cut), without holding up boot.
          boot.supportedFilesystems.nfs = lib.mkIf (lib.any onNas mine) true;
          # (Each state path, and a Compose app's named volumes.)
          systemd.mounts = lib.concatMap (
            a:
            lib.zipListsWith (path: mountPoint: {
              what = "${nasAddress}:${nasPath a path}";
              where = mountPoint;
              type = "nfs";
              options = "nfsvers=4.2,_netdev,retry=10";
              after = [ "network-online.target" ];
              wants = [ "network-online.target" ];
              mountConfig.TimeoutSec = "11min";
            }) (a.state ++ lib.optionals (a.nixos == null) (composeVolumes a)) (statePaths a)
          ) (lib.filter onNas mine);

          # Their Secrets, from the same files the cluster gets.
          sops.secrets = lib.listToAttrs (
            lib.concatMap (
              a:
              lib.mapAttrsToList (
                var: ref:
                lib.nameValuePair (secretName a var) {
                  sopsFile = secretFile a.namespace ref.secret;
                  format = "yaml";
                  key = "stringData/${ref.key}";
                }
              ) a.secretEnv
              # Keys as files (a catalog entry's secrets): root's, at
              # /run/secrets/<name>, where its app.secretFiles points. A
              # new value restarts its main unit (on Kubernetes its pod
              # rolls).
              ++ lib.mapAttrsToList (
                n: ref:
                lib.nameValuePair n {
                  sopsFile = secretFile a.namespace ref.secret;
                  format = "yaml";
                  key = "stringData/${ref.key}";
                  restartUnits = [ (unitOf a) ];
                }
              ) a.secretFiles
            ) mine
          );
          sops.templates = lib.listToAttrs (
            map (
              a:
              lib.nameValuePair "native-${a.name}.env" {
                content = lib.concatStrings (
                  lib.mapAttrsToList (var: _: "${var}=${config.sops.placeholder.${secretName a var}}\n") a.secretEnv
                );
              }
            ) (lib.filter (a: a.secretEnv != { }) mine)
          );

          # Each app's state for monitoring (NixlabNativeAppDown).
          systemd.services.nixlab-native-apps-metrics = lib.mkIf derived.monitoring.enable {
            description = "nixlab: native apps' state for node-exporter";
            serviceConfig.Type = "oneshot";
            path = [
              pkgs.systemd
              pkgs.coreutils
            ];
            script = ''
              d=/var/lib/nixlab-metrics; mkdir -p $d
              {
                echo "# TYPE nixlab_native_app_up gauge"
                ${lib.concatMapStrings (
                  a:
                  let
                    unit = unitOf a;
                  in
                  ''
                    if systemctl is-active --quiet ${unit}; then up=1; else up=0; fi
                    echo "nixlab_native_app_up{app=\"${a.name}\",unit=\"${unit}\"} $up"
                  ''
                ) mine}
              } > $d/native-apps.prom.tmp
              mv $d/native-apps.prom.tmp $d/native-apps.prom
            '';
          };
          systemd.timers.nixlab-native-apps-metrics = lib.mkIf derived.monitoring.enable {
            wantedBy = [ "timers.target" ];
            timerConfig = {
              OnBootSec = "1m";
              OnUnitActiveSec = "1m";
            };
          };
        }
        {
          # Backed up like Kubernetes apps' volumes (backupScript), on the
          # same schedule.
          systemd.services = lib.mkIf backups (
            lib.listToAttrs (
              map (
                a:
                lib.nameValuePair "nixlab-backup-${a.name}" {
                  description = "nixlab: back ${a.name} up";
                  after = [ "network-online.target" ];
                  wants = [ "network-online.target" ];
                  path = [
                    pkgs.restic
                    pkgs.systemd
                    pkgs.coreutils
                  ];
                  script = backupScript a;
                  # Only what changed is uploaded (minutes); the app is
                  # stopped meanwhile, so a run still going after 6 hours
                  # is stopped, and the app started again (its trap).
                  serviceConfig = resticService // {
                    Type = "oneshot";
                    TimeoutStartSec = "6h";
                  };
                }
              ) backedUp
            )
          );
          systemd.timers = lib.mkIf backups (
            lib.listToAttrs (
              map (
                a:
                lib.nameValuePair "nixlab-backup-${a.name}" {
                  wantedBy = [ "timers.target" ];
                  timerConfig = {
                    OnCalendar = onCalendar;
                    Persistent = true;
                  };
                }
              ) backedUp
            )
          );
          environment.systemPackages = lib.mkIf backups (
            resticWrappers ++ lib.optional (backedUp != [ ]) restoreApp
          );
        }
        {
          assertions = map (a: {
            assertion = unitKnown a;
            message = "nixlab.app ${a.name}: env and secretEnv go to the app's systemd service, but its nixos module has none named ${a.name}, nor one with its state (${lib.concatStringsSep ", " a.state}): name the app like its service, or set them in the module (systemd.services.<name>.environment)";
          }) withEnv;
          systemd.services = lib.listToAttrs (
            map (
              a:
              lib.nameValuePair (unitName a) {
                environment = a.env;
                serviceConfig.EnvironmentFile = lib.optional (
                  a.secretEnv != { }
                ) config.sops.templates."native-${a.name}.env".path;
              }
            ) (lib.filter unitKnown withEnv)
          );
        }
        {
          # An app with data on the NAS starts once its mounts are there.
          systemd.services =
            lib.listToAttrs (
              map (
                a:
                lib.nameValuePair (unitName a) {
                  unitConfig.RequiresMountsFor = statePaths a;
                }
              ) (lib.filter (a: onNas a && a.state != [ ]) mine)
            )
            # A Compose app's other services live in its container's network: they
            # restart with it.
            // lib.listToAttrs (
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
        }
      ]
    ))

    # The shared backup credentials (secrets/k8s/_shared/backup-credentials.yaml):
    # for the backups, takeovers and retire steps here.
    (lib.mkIf needsCreds {
      sops.secrets = lib.genAttrs [ "native-restic-password" "native-s3-key-id" "native-s3-secret" ] (n: {
        sopsFile = creds;
        format = "yaml";
        key =
          "stringData/"
          + {
            native-restic-password = "RESTIC_PASSWORD";
            native-s3-key-id = "AWS_ACCESS_KEY_ID";
            native-s3-secret = "AWS_SECRET_ACCESS_KEY";
          }
          .${n};
      });
      sops.templates."native-restic-s3.env".content = ''
        AWS_ACCESS_KEY_ID=${config.sops.placeholder.native-s3-key-id}
        AWS_SECRET_ACCESS_KEY=${config.sops.placeholder.native-s3-secret}
        AWS_DEFAULT_REGION=${b.appsRepository.region}
      '';
    })

    # The runtime switch, this node's side (modules/apps/handover).
    {
      # An app handed over to this node: its takeover before it starts
      # (and, on a conflict, instead of it). It may wait up to 30 minutes
      # for the other side, and the app with it.
      systemd.services =
        lib.listToAttrs (
          map (
            a:
            let
              e = handovers.${a.name};
            in
            lib.nameValuePair "nixlab-handover-${a.name}" {
              description = "nixlab: take ${a.name}'s data over from Kubernetes, if it's handed over";
              after = [ "network-online.target" ];
              wants = [ "network-online.target" ];
              before = [ (unitOf a) ];
              requiredBy = [ (unitOf a) ];
              unitConfig.RequiresMountsFor = statePaths a;
              path = [
                pkgs.restic
                pkgs.coreutils
              ];
              # Never given up on: a run that fails (S3 down) or holds (its
              # data not here yet after 30 minutes: exit 4) is tried again,
              # 1 minute later, then less often (up to 15 minutes); not a
              # conflict (exit 3: yours to resolve). The one that works
              # starts the app, whose own start failed with it.
              unitConfig.StartLimitIntervalSec = 0;
              serviceConfig = resticService // {
                Type = "oneshot";
                RemainAfterExit = true;
                TimeoutStartSec = "${toString (h.waitSeconds / 60 + 10)}min";
                Restart = "on-failure";
                RestartSec = "1min";
                RestartSteps = 4;
                RestartMaxDelaySec = "15min";
                RestartPreventExitStatus = 3;
                ExecStartPost = toString (
                  pkgs.writeShellScript "nixlab-handover-${a.name}-start" ''
                    retry=/run/nixlab/handover/${a.name}.takeover.retry
                    if [ -e "$retry" ]; then
                      rm -f "$retry"
                      ${pkgs.systemd}/bin/systemctl start --no-block ${lib.escapeShellArg (unitOf a)}
                    fi
                  ''
                );
              };
              script = handoverScript {
                role = "takeover";
                holdExit = true;
                app = a.name;
                inherit (e) marker oldRepo keepOldData;
                # (One owner for the app: its first path's.)
                owner = takeoverOwner a (lib.head a.state);
                paths = map (p: {
                  dir = if a.nixos == null then dataDir a p else persisted a p;
                  repo = repoOf a p;
                }) a.state;
              };
            }
          ) takeovers
        )
        # An app now on Kubernetes whose data is here: its retire step, at
        # once and every 15 minutes (it only acts while the data is here
        # and not handed over yet; with keepOldData = false, it deletes it
        # once taken).
        // lib.listToAttrs (
          map (
            e:
            lib.nameValuePair "nixlab-handover-retire-${e.name}" {
              description = "nixlab: hand ${e.name}'s data over to Kubernetes, while it's here";
              after = [ "network-online.target" ];
              wants = [ "network-online.target" ];
              wantedBy = [ "multi-user.target" ];
              path = [
                pkgs.restic
                pkgs.coreutils
              ];
              # A failed run is tried again, 30 seconds later, then less
              # often (up to 10 minutes), 5 times an hour at most; the timer
              # starts it again after that (nixlab_handover_failed meanwhile:
              # NixlabHandoverStuck).
              unitConfig = {
                StartLimitIntervalSec = "1h";
                StartLimitBurst = 5;
              };
              serviceConfig = resticService // {
                Type = "oneshot";
                Restart = "on-failure";
                RestartSec = "30s";
                RestartSteps = 5;
                RestartMaxDelaySec = "10min";
              };
              script = handoverScript {
                role = "retire";
                app = e.name;
                inherit (e) marker keepOldData;
                paths = map (p: {
                  dir = retireDir e p.native;
                  inherit (p) repo;
                }) e.paths;
              };
            }
          ) retirees
        );
      systemd.timers = lib.listToAttrs (
        map (
          e:
          lib.nameValuePair "nixlab-handover-retire-${e.name}" {
            wantedBy = [ "timers.target" ];
            timerConfig = {
              OnBootSec = "2min";
              OnUnitActiveSec = "15min";
            };
          }
        ) retirees
      );
    }
  ];
}
