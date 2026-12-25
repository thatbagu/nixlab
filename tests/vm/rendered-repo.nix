# The rendered branch for a VM test's Argo CD (the lab's gitRepository,
# http://192.168.1.1:8000/rendered.git), as CI pushes it, by tag (the
# images are preloaded):
# - module: the rendered-repo unit, which serves env (the first render)
#   over git's smart HTTP protocol, before the units in before start
# - serve: nixlab-test-serve <render> pushes another render
# - argoApps, argoSettled: Argo CD's Applications, and whether every app
#   synced
#
# Both the working tree and the bare repo live on /persist, not /run (tmpfs)
# or /srv (the ephemeral root): on a real lab the rendered branch is GitHub,
# untouched by the node's own reboot, so a VM test that reboots the node
# (try-demo.nix's chapter 2) has to keep serving the SAME history across one
# too, not reset to the first render again -- the unit only initializes it
# once (the bare repo missing is "never served before"); every later start,
# reboot included, just resumes serving what's already there.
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
  workDir = "/persist/rendered-repo/work";
  gitDir = "/persist/rendered-repo/git";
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
        if [ ! -d ${gitDir}/rendered.git ]; then
          rm -rf ${workDir} ${gitDir}; mkdir -p ${workDir} ${gitDir}
          cp -rL ${env}/. ${workDir}/ && chmod -R u+w ${workDir}
          find ${workDir} -name '*.yaml' -exec sed -i -E 's/@sha256:[0-9a-f]{64}//' {} +
          cd ${workDir}
          git init -q -b k8s-rendered && git add -A
          git -c user.email=ci@test -c user.name=ci commit -qm render
          git clone -q --bare ${workDir} ${gitDir}/rendered.git
          ${extraSetup}
        fi
        exec python3 ${./git-http.py} ${gitDir} 8000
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
    rsync -aL --delete --exclude .git "$1"/ ${workDir}/ && chmod -R u+w ${workDir}
    find ${workDir} -name '*.yaml' -exec sed -i -E 's/@sha256:[0-9a-f]{64}//' {} +
    cd ${workDir} && git add -A && git -c user.email=ci@test -c user.name=ci commit -qm "render $1" && git push -q ${gitDir}/rendered.git k8s-rendered
  '';

  inherit gitDir;
  argoApps = "${k} -n argocd get applications -o custom-columns=A:.metadata.name,S:.status.sync.status,H:.status.health.status --no-headers";
  argoSettled = "${argoApps} >&2; [ $(${argoApps} | wc -l) -ge 2 ] && [ -z \"$(${argoApps} | grep -v 'Synced *Healthy')\" ]";
}
