# Each native app's state for monitoring (NixlabNativeAppDown).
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
  inherit (shared) mine unitOf;
in
{
  config = lib.mkIf (mine != [ ]) {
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
  };
}
