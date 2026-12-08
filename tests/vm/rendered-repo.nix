# The rendered branch for a VM test's Argo CD (the lab's gitRepository,
# http://192.168.1.1:8000/rendered.git), as CI pushes it, by tag (the
# images are preloaded):
# - module: the rendered-repo unit, which serves env (the first render)
#   over git's smart HTTP protocol, before the units in before start
# - serve: nixlab-test-serve <render> pushes another render
# - argoApps, argoSettled: Argo CD's Applications, and whether every app
#   synced
{
  pkgs,
  env,
  before,
  # More setup of the bare repository, before it's served.
  extraSetup ? "",
  # Whether a switch restarts the unit (and serves the new env from scratch).
  restartIfChanged ? false,
}:

let
  inherit (pkgs) lib;
  k = "k3s kubectl";
in
rec {
  module = {
    systemd.services.rendered-repo = {
      wantedBy = [ "multi-user.target" ];
      inherit before;
      path = with pkgs; [
        git
        gnused
        python3
      ];
      inherit restartIfChanged;
      script = ''
        rm -rf /run/rendered /srv/git; mkdir -p /run/rendered /srv/git
        cp -rL ${env}/. /run/rendered/ && chmod -R u+w /run/rendered
        find /run/rendered -name '*.yaml' -exec sed -i -E 's/@sha256:[0-9a-f]{64}//' {} +
        cd /run/rendered
        git init -q -b k8s-rendered && git add -A
        git -c user.email=ci@test -c user.name=ci commit -qm render
        git clone -q --bare /run/rendered /srv/git/rendered.git
        ${extraSetup}exec python3 ${./git-http.py} /srv/git 8000
      '';
    };
  };

  serve = pkgs.writeShellScriptBin "nixlab-test-serve" ''
    set -euo pipefail
    export PATH=${
      lib.makeBinPath (
        with pkgs;
        [
          git
          gnused
          coreutils
          findutils
          rsync
        ]
      )
    }
    # -L: the render's app directories are symlinks into the store.
    rsync -aL --delete --exclude .git "$1"/ /run/rendered/ && chmod -R u+w /run/rendered
    find /run/rendered -name '*.yaml' -exec sed -i -E 's/@sha256:[0-9a-f]{64}//' {} +
    cd /run/rendered && git add -A && git -c user.email=ci@test -c user.name=ci commit -qm "render $1" && git push -q /srv/git/rendered.git k8s-rendered
  '';

  argoApps = "${k} -n argocd get applications -o custom-columns=A:.metadata.name,S:.status.sync.status,H:.status.health.status --no-headers";
  argoSettled = "${argoApps} >&2; [ $(${argoApps} | wc -l) -ge 2 ] && [ -z \"$(${argoApps} | grep -v 'Synced *Healthy')\" ]";
}
