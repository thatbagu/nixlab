{
  lib,
  pkgs,
  nixidyEnv,
  engine,
  network,
  cfg,
  ...
}:

with lib;
# The pod network, if k3s doesn't bring its own (Cilium, k8s/backends/network/):
# nothing runs without it, the GitOps controller included, so the master
# installs it once, from the render; the controller then takes it over.
# (Without GitOps, k3s' auto-deploy directory has it like every app.)
mkIf (network.bootstrap != null && engine != null) {
  systemd.services.nixlab-network-bootstrap = {
    description = "Install the pod network (${network.name}) on a fresh cluster";
    after = [ "k3s.service" ];
    wants = [ "k3s.service" ];
    wantedBy = [ "multi-user.target" ];
    path = [ pkgs.kubectl ];
    environment.KUBECONFIG = "/etc/rancher/k3s/k3s.yaml";
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      Restart = "on-failure";
      RestartSec = 30;
    };
    script = ''
      set -o pipefail
      until kubectl get --raw /readyz >/dev/null 2>&1; do
        echo "Waiting for the Kubernetes API..."
        sleep 5
      done
      cd ${nixidyEnv.environmentPackage}/${network.bootstrap}
      # Installed already (its DaemonSets exist): the GitOps controller
      # manages it from here.
      installed=1
      for f in DaemonSet-*.yaml; do kubectl get -f "$f" >/dev/null 2>&1 || installed=0; done
      if [ "$installed" = 1 ]; then echo "${network.name} is installed; the GitOps controller manages it."; exit 0; fi
      echo "Installing ${network.name}..."
      ${
        if cfg.stripImageDigests then
          ''
            # (Offline VM tests: images preloaded by tag.)
            tmp=$(mktemp -d); cp ./*.yaml "$tmp"/; chmod u+w "$tmp"/*.yaml
            sed -i -E 's/@sha256:[0-9a-f]{64}//' "$tmp"/*.yaml; cd "$tmp"
          ''
        else
          ""
      }kubectl apply --server-side --force-conflicts -f .
    '';
  };
}
