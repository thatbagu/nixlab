{
  config,
  lib,
  pkgs,
  hostname,
  userVars,
  ...
}:

# The nodes upgrade themselves from main of your repository (gitRepository;
# see vars.nix "UPDATES"):
# - nightly (the default): every node builds main and switches to it, one
#   node at a time with the master first. It reboots only when the kernel or
#   initrd changed, and only inside the reboot window. With Kubernetes, each
#   node also waits for the nodes before it to have upgraded and be Ready,
#   follows the commit they upgraded to, stops when one of them failed, and
#   drains itself before a reboot (gate.nix). And a node whose pod waits for
#   a catalog app's NixOS image (built at its switch) switches to main by
#   itself within minutes, without a reboot (imageSwitch; gate.nix
#   imageUpgrade).
# - continuous: comin on every node pulls main every pollSeconds and deploys
#   each new commit; a commit that fails to build or switch leaves the node on
#   its last good system, staggered (masters first, staggerSeconds apart).
#   No reboots: a new kernel waits for the next one.
let
  vars = userVars;
  cfg = {
    enable = true;
    mode = "nightly";
    pollSeconds = 60;
    staggerSeconds = 60;
    time = "03:30";
    spacingMinutes = 15;
    waitMinutes = 120;
    drainMinutes = 15;
    imageSwitch = true;
    allowReboot = true;
    rebootWindow = {
      lower = "03:00";
      upper = "06:00";
    };
  }
  // (vars.autoUpgrade or { });

  # Master first, then the workers by name; each starts spacingMinutes later.
  order = lib.sort (a: b: if a.master != b.master then a.master else a.hostname < b.hostname) (
    lib.attrValues vars.nodes
  );
  position = lib.lists.findFirstIndex (n: n.hostname == hostname) 0 order;

  toMinutes =
    t:
    let
      p = map lib.toIntBase10 (lib.splitString ":" t);
    in
    builtins.elemAt p 0 * 60 + builtins.elemAt p 1;
  pad = n: lib.fixedWidthString 2 "0" (toString n);
  fromMinutes = m: "${pad (lib.mod (m / 60) 24)}:${pad (lib.mod m 60)}";
  start = fromMinutes (toMinutes cfg.time + position * cfg.spacingMinutes);

  # The flake names each node's configuration after its key in nodes, which
  # can differ from its hostname.
  configName = lib.findFirst (n: vars.nodes.${n}.hostname == hostname) hostname (
    lib.attrNames vars.nodes
  );

  # gitRepository is the https URL Argo CD uses; Nix fetches it as a git flake.
  flake = "git+${vars.gitRepository}?ref=main#${configName}";

  nightly = cfg.enable && cfg.mode == "nightly";
  continuous = cfg.enable && cfg.mode == "continuous";
  metrics = vars.monitoring.enable or false;
  kube = vars.kubernetes.enable or true;
  # Without Kubernetes there's nothing cluster-wide to wait on or drain to:
  # those nodes keep upgrading by the clock alone (docs/updates.md).
  gated = nightly && kube;
  # Switch by itself for a missing catalog image: with continuous deploys the
  # node already switches to each commit.
  imageSwitch = gated && cfg.imageSwitch;
  isMaster = (lib.findFirst (n: n.hostname == hostname) { } order).master or false;

  # Each upgrade's result, for monitoring's NixlabUpgradeFailed alert
  # (node-exporter reads the directory). $1: 1 (worked) or 0.
  writeMetrics = ''
    d=/var/lib/nixlab-metrics; mkdir -p $d
    # mode: continuous deploys run only when there's a new commit, so their
    # last run says nothing about whether upgrades still work.
    printf 'nixlab_upgrade_success{mode="%s"} %s\nnixlab_upgrade_last_run_timestamp_seconds{mode="%s"} %s\n' \
      ${cfg.mode} "$1" ${cfg.mode} "$(${pkgs.coreutils}/bin/date +%s)" > $d/upgrade.prom.tmp
    mv $d/upgrade.prom.tmp $d/upgrade.prom
  '';

  gateArgs = {
    inherit
      pkgs
      lib
      hostname
      configName
      metrics
      writeMetrics
      ;
    inherit (cfg) allowReboot rebootWindow;
    repo = "git+${vars.gitRepository}";
    earlier = map (n: n.hostname) (lib.take position order);
    drain = lib.length order > 1;
    waitSeconds = cfg.waitMinutes * 60;
    drainSeconds = cfg.drainMinutes * 60;
    nix = config.nix.package;
    inherit (config.system.build) nixos-rebuild;
    shutdown = config.systemd.package;
    systemctl = config.systemd.package;
    pendingFile = "/var/lib/nixlab-upgrade/pending";
    # A master reads the nodes with its admin kubeconfig, a worker with k3s'
    # controller credentials (gate.nix).
    readKubeconfig =
      if isMaster then
        "/etc/rancher/k3s/k3s.yaml"
      else
        "/var/lib/rancher/k3s/agent/k3scontroller.kubeconfig";
    catalogRepository = (import ../../../../lib/oci.nix { inherit lib; }).repository "";
  }
  // config.modules.autoUpgrade.testOverrides;
  gate = import ./gate.nix gateArgs // {
    args = gateArgs;
  };
in
{
  options.modules.autoUpgrade.testOverrides = lib.mkOption {
    type = lib.types.attrsOf lib.types.anything;
    default = { };
    internal = true;
    description = "VM tests: arguments of gate.nix to replace (stand-in commands, paths).";
  };
  # (For the tests: the scripts, and what they were made from.)
  options.modules.autoUpgrade.gate = lib.mkOption {
    type = lib.types.raw;
    readOnly = true;
    internal = true;
    default = gate;
  };

  config.system.autoUpgrade = lib.mkIf nightly {
    enable = true;
    inherit flake;
    dates = start;
    # Fetch main again every night instead of using a cached copy.
    flags = [
      "--refresh"
      "--print-build-logs"
    ];
    randomizedDelaySec = "0";
    persistent = true; # a node that was off at its time catches up at boot
    inherit (cfg) allowReboot;
    inherit (cfg) rebootWindow;
  };

  config.services.comin = lib.mkIf continuous {
    enable = true;
    # Staggered, masters first: the first node deploys at once, each next
    # one staggerSeconds later (comin confirms the deploy after the delay).
    deployConfirmer =
      if position == 0 || cfg.staggerSeconds == 0 then
        { mode = "without"; }
      else
        {
          mode = "auto";
          autoconfirm_duration = position * cfg.staggerSeconds;
        };
    # comin builds nixosConfigurations.<hostname>.
    hostname = configName;
    remotes = [
      {
        name = "origin";
        url = vars.gitRepository;
        branches.main.name = "main";
        poller.period = cfg.pollSeconds;
      }
    ];
    # The result of each deploy, and the commit it deployed (nix run .#status).
    postDeploymentCommand = pkgs.writeShellScript "nixlab-comin-deployed" ''
      [ "$COMIN_STATUS" = done ] || [ "$COMIN_STATUS" = failed ] || exit 0
      mkdir -p /var/lib/nixlab
      printf '%s %s\n' "$COMIN_GIT_SHA" "$COMIN_STATUS" > /var/lib/nixlab/deployed
      ${lib.optionalString metrics ''
        set -- "$([ "$COMIN_STATUS" = done ] && echo 1 || echo 0)"
        ${writeMetrics}
      ''}
    '';
    # A commit that fails to build never reaches the deploy step (nor
    # postDeploymentCommand): record the failure here (COMIN_STATUS is
    # "built", "already built" or "failed").
    postBuildCommand = lib.mkIf metrics (
      pkgs.writeShellScript "nixlab-comin-built" ''
        [ "$COMIN_STATUS" = failed ] || exit 0
        set -- 0
        ${writeMetrics}
      ''
    );
  };

  config.systemd.services = lib.mkMerge [
    {
      nixos-upgrade.serviceConfig.ExecStopPost = lib.mkIf (nightly && metrics && !gated) (
        pkgs.writeShellScript "nixlab-upgrade-metrics" ''
          set -- "$([ "$SERVICE_RESULT" = success ] && echo 1 || echo 0)"
          ${writeMetrics}
        ''
      );
    }
    (lib.mkIf gated {
      # The gate, the upgrade (pinned to the commit the gate chose) and the
      # drain before a reboot replace nixpkgs' script (gate.nix).
      nixos-upgrade = {
        script = lib.mkForce (lib.getExe gate.upgrade);
        serviceConfig.ExecStopPost = lib.getExe gate.report;
      };
      # After a reboot for an upgrade: uncordon once Ready. Only when a
      # drain is pending, and never holding up the boot: Type=simple is
      # started (not finished) for multi-user.target, which a oneshot
      # waiting for k3s would block.
      nixlab-upgrade-rejoin = {
        description = "Uncordon this node after its upgrade's reboot";
        wantedBy = [ "multi-user.target" ];
        after = [ "k3s.service" ];
        restartIfChanged = false;
        unitConfig.ConditionPathExists = gate.args.pendingFile;
        serviceConfig = {
          Type = "simple";
          ExecStart = lib.getExe gate.rejoin;
        };
      };
    })
    (lib.mkIf imageSwitch {
      # A pod on this node waits for a catalog image: switch to main now.
      nixlab-image-upgrade = {
        description = "Upgrade this node when a catalog image it needs is missing";
        after = [ "k3s.service" ];
        # It waits for the upgrade it starts: the switch mustn't stop it.
        restartIfChanged = false;
        serviceConfig = {
          Type = "oneshot";
          ExecStart = lib.getExe gate.imageUpgrade;
        };
      };
    })
  ];
  config.systemd.timers.nixlab-image-upgrade = lib.mkIf imageSwitch {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnBootSec = "5min";
      OnUnitInactiveSec = "3min";
    };
  };
  config.environment.persistence."/persist".directories = lib.mkIf cfg.enable (
    lib.optional metrics "/var/lib/nixlab-metrics"
    # A drain pending across the upgrade's reboot (gate.nix).
    ++ lib.optional gated "/var/lib/nixlab-upgrade"
    # comin's state: what it deployed, so a reboot doesn't redeploy.
    ++ lib.optional continuous "/var/lib/comin"
    # comin's last deploy; the commit imageSwitch last upgraded for.
    ++ lib.optional (continuous || imageSwitch) "/var/lib/nixlab"
  );
}
