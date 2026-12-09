# nix run .#rekey, for real (age, sops, git) in the build sandbox, with an
# ssh stub standing in for the nodes (each one's /persist is a directory
# here): both keys work in between, the old one goes only once pushed.
{
  pkgs,
  mkTools,
  baseVars,
  testLib,
  tools,
}:

let
  # With the test nodes (init: the template's).
  inherit ((mkTools { vars = baseVars; })) rekey;
  K = "$HOME/.config/sops/age/keys.txt";
  ssh = pkgs.writeShellScriptBin "fake-ssh" ''
    host=''${*: -2:1}; host=''${host#*@}; cmd=$(${testLib.sshCommand} "''${*: -1}")
    cmd=''${cmd#sudo }; cmd=''${cmd//\/persist/$NODES/$host/persist}
    exec bash -c "$cmd"
  '';
  systemctl = pkgs.writeShellScriptBin "systemctl" ''echo "$*" >> "$NODES/systemctl.log"'';
  keysIn = f: "grep -c AGE-SECRET-KEY ${f}";
in
testLib.withFishLogin [ "tool-rekey" ] {
  tool-rekey = testLib.mkSandboxTest {
    name = "rekey";
    runtimeInputs = [
      tools.init
      rekey
      ssh
      systemctl
    ]
    ++ (with pkgs; [
      sops
      git
    ]);
    setup = ''
        cp -r ${../../template} repo && chmod -R u+w repo && cd repo
        printf 'pw-test-1\npw-test-1\n' | nixlab-init >/dev/null
        export NIXLAB_SSH=fake-ssh NODES=$PWD/../nodes
        for n in tmaster.local tworker.local; do install -D -m 400 ${K} $NODES/$n/persist/etc/sops-nix/keys.txt; done
        cp ${K} ../old.key
      # A cluster Secret as it is before the rekey: for the old key only.
      cp secrets/k8s/pihole-system/pihole-admin.yaml ../stale.yaml
        git init -q && git config user.email t@t && git config user.name t && git add -A && git commit -qm init
        git init -q --bare ../remote.git && git remote add origin ../remote.git && git push -q origin HEAD:main
    '';
    steps = [
      {
        desc = "dry run";
        succeed = "nixlab-rekey --dry-run | grep -c 'Would create a new age key' >/dev/null";
      }
      {
        desc = "rekey runs (--no-commit: the steps below commit by hand)";
        succeed = "nixlab-rekey --no-commit >out 2>&1 || { cat out >&2; false; }";
      }
      {
        desc = "both keys on the workstation";
        succeed = "[ $(${keysIn K}) = 2 ]";
      }
      {
        desc = "both keys on every node";
        succeed = "for n in tmaster.local tworker.local; do [ $(${keysIn "$NODES/$n/persist/etc/sops-nix/keys.txt"}) = 2 ] || exit 1; done";
      }
      {
        desc = "the cluster's copy refreshed, from the master only";
        succeed = "[ \"$(grep -c 'restart nixlab-age-key' $NODES/systemctl.log)\" = 1 ]";
      }
      {
        desc = "secrets.yaml opens with both keys on file (the nodes' view)";
        succeed = "SOPS_AGE_KEY_FILE=$NODES/tworker.local/persist/etc/sops-nix/keys.txt sops -d secrets.yaml >/dev/null";
      }
      # (HOME: sops would also try ~/.config/sops/age/keys.txt.)
      {
        desc = "but not with the old key alone";
        fail = "HOME=/nonexistent XDG_CONFIG_HOME=/nonexistent SOPS_AGE_KEY_FILE=../old.key sops -d secrets.yaml >/dev/null 2>&1";
      }
      {
        desc = "the cluster's Secrets (secrets/k8s/) don't open with the old key alone either";
        fail = "HOME=/nonexistent XDG_CONFIG_HOME=/nonexistent SOPS_AGE_KEY_FILE=../old.key sops -d secrets/k8s/pihole-system/pihole-admin.yaml >/dev/null 2>&1";
      }
      {
        desc = "but do with the new one";
        succeed = "sops -d secrets/k8s/pihole-system/pihole-admin.yaml >/dev/null";
      }
      {
        desc = "the cluster's own key (init made it) is left alone: it still opens secrets/k8s/, and not secrets.yaml";
        succeed = "SOPS_AGE_KEY_FILE=${K} sops -d --extract '[\"cluster_age_key\"]' secrets.yaml > ../cluster.key && HOME=/nonexistent XDG_CONFIG_HOME=/nonexistent SOPS_AGE_KEY_FILE=../cluster.key sops -d secrets/k8s/pihole-system/pihole-admin.yaml >/dev/null && ! HOME=/nonexistent XDG_CONFIG_HOME=/nonexistent SOPS_AGE_KEY_FILE=../cluster.key sops -d secrets.yaml >/dev/null 2>&1";
      }
      {
        desc = "a second rekey before --finish is refused";
        fail = "nixlab-rekey >/dev/null 2>&1";
      }
      {
        desc = "with --no-commit it says what to commit, secrets/k8s/ too";
        succeed = "grep -c 'Not committed (--no-commit): review, then commit and push .sops.yaml secrets.yaml secrets/k8s' out >/dev/null";
      }
      {
        desc = "--finish refuses before the commit";
        succeed = "! nixlab-rekey --finish 2>err && grep -c 'Commit and push' err >/dev/null";
      }
      {
        desc = "--finish refuses with only .sops.yaml and secrets.yaml committed (the cluster's Secrets aren't yet)";
        succeed = "git commit -q .sops.yaml secrets.yaml -m part && ! nixlab-rekey --finish 2>err && grep -c 'secrets/k8s' err >/dev/null";
      }
      {
        desc = "--finish refuses before the push";
        succeed = "git commit -qam rekey && ! nixlab-rekey --finish 2>err && grep -c 'Push first' err >/dev/null";
      }
      # Checked with the new key alone: your keys.txt (both keys until --finish)
      # mustn't make it pass.
      {
        desc = "--finish refuses while a cluster Secret is still for the old key only";
        succeed = "cp ../stale.yaml secrets/k8s/pihole-system/pihole-admin.yaml && ! nixlab-rekey --finish 2>err && grep -c \"pihole-admin.yaml doesn't open with the new key alone\" err >/dev/null && git checkout -- secrets/k8s";
      }
      {
        desc = "--finish, once pushed";
        succeed = "git push -q origin HEAD:main && git fetch -q origin && nixlab-rekey --finish >/dev/null";
      }
      {
        desc = "one key left everywhere";
        succeed = "[ $(${keysIn K}) = 1 ] && for n in tmaster.local tworker.local; do [ $(${keysIn "$NODES/$n/persist/etc/sops-nix/keys.txt"}) = 1 ] || exit 1; done";
      }
      {
        desc = "and it opens secrets.yaml";
        succeed = "sops -d secrets.yaml >/dev/null && SOPS_AGE_KEY_FILE=$NODES/tmaster.local/persist/etc/sops-nix/keys.txt sops -d secrets.yaml >/dev/null";
      }
      {
        desc = "the old key is set aside, not lost";
        succeed = "diff <(grep AGE-SECRET-KEY ../old.key) <(grep AGE-SECRET-KEY ${K}.retired-*)";
      }
      {
        desc = "--finish again: nothing to do";
        succeed = "nixlab-rekey --finish | grep -c 'nothing to finish' >/dev/null";
      }
      {
        desc = "the next rekey commits and pushes what it changed itself, and --finish can follow at once";
        succeed = ''
          nixlab-rekey >out 2>&1 || { cat out >&2; false; }
          [ "$(git log -1 --format=%s)" = "rekey: secrets encrypted for the new age key" ]
          git diff --quiet HEAD -- .sops.yaml secrets.yaml secrets/k8s
          [ "$(git rev-parse HEAD)" = "$(git --git-dir=../remote.git rev-parse "$(git symbolic-ref --short HEAD)")" ]
          nixlab-rekey --finish >/dev/null
        '';
      }
    ];
  };
}
