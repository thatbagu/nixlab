{
  lib,
  pkgs,
  derived,
  nixidyEnv,
  gitops,
  engine,
  cfg,
  network,
  ...
}:

with lib;
mkMerge [
  # Switching engines (or turning GitOps off) on a running cluster: the
  # engines not in use are removed first, leaving what they deployed for the
  # one in use (or k3s' auto-deploy) to take over. A no-op on every other
  # boot.
  {
    systemd.services.nixlab-gitops-handover =
      let
        others = lib.filterAttrs (key: _: engine == null || key != derived.gitopsEngine) gitops.engines;
        steps = lib.mapAttrsToList (_: e: e.uninstall { inherit pkgs; }) others;
      in
      mkIf (others != { }) {
        description = "Remove the GitOps engines not in use, keeping what they deployed";
        after = [ "k3s.service" ];
        wants = [ "k3s.service" ];
        before =
          lib.optional (engine != null)
            "${
              (engine.bootstrap {
                inherit pkgs nixidyEnv;
                k8sVars = derived;
              }).name
            }.service";
        wantedBy = [ "multi-user.target" ];
        path = lib.unique (lib.concatMap (s: s.path) steps);
        environment.KUBECONFIG = "/etc/rancher/k3s/k3s.yaml";
        script = ''
          until kubectl get --raw /readyz >/dev/null 2>&1; do sleep 5; done
          ${lib.concatMapStrings (s: "(\n${s.script}\n)\n") steps}
        '';
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          Restart = "on-failure";
          RestartSec = 30;
        };
      };
  }

  # Zero-touch bootstrap: the GitOps engine (gitops/<engine>) installs
  # itself from the same render CI produces, once, on a fresh cluster.
  (mkIf (engine != null && cfg.bootstrap) (
    let
      # (Offline VM tests: the render without image digests, see stripImageDigests.)
      env =
        if cfg.stripImageDigests then
          nixidyEnv
          // {
            environmentPackage = pkgs.runCommand "nixlab-render-by-tag" { } ''
              cp -rL ${nixidyEnv.environmentPackage} $out; chmod -R u+w $out
              find $out -name '*.yaml' -exec sed -i -E 's/@sha256:[0-9a-f]{64}//' {} +
            '';
          }
        else
          nixidyEnv;
      b = engine.bootstrap {
        inherit pkgs;
        k8sVars = derived;
        nixidyEnv = env;
      };
    in
    {
      systemd.services.${b.name} = {
        inherit (b) description path script;
        after = [
          "k3s.service"
          "nixlab-age-key.service"
        ]
        ++ optional (network.bootstrap != null) "nixlab-network-bootstrap.service";
        wants = [
          "k3s.service"
          "nixlab-age-key.service"
        ]
        ++ optional (network.bootstrap != null) "nixlab-network-bootstrap.service";
        wantedBy = [ "multi-user.target" ];
        environment.KUBECONFIG = "/etc/rancher/k3s/k3s.yaml";
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          Restart = "on-failure";
          RestartSec = 30;
        };
      };
    }
  ))
]
