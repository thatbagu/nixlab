# nixlab secrets on the nodes' secrets (secrets.yaml's top-level keys): which
# exist comes from the nodes' config (every sops.secrets entry for
# secrets.yaml, here a test lab's with a UPS, Tailscale, a NAS user and a
# module of yours), list shows them set or missing without a value, set
# writes one encrypted and never echoes it, sync generates only the missing
# ones that can be, get prints only the one asked for, a name the config
# doesn't declare is refused, and a change is committed and pushed
# (--no-commit: not; --apply: nixlab upgrade).
{
  expect,
  is,
  lib,
  mkTestLab,
  mkTools,
  pkgs,
  templateSecretsData,
  testLib,
  tools,
}:

let
  lab = mkTestLab {
    overrides = {
      ups = {
        enable = true;
        node = "tmaster";
      };
      tailscale.enable = true;
      nas = {
        enable = true;
        node = "tmaster";
        pool = {
          layout = "single";
          disks = [ "/dev/sdb" ];
        };
        users = [ "alice" ];
      };
    };
    extraNixosModules = [
      {
        # One of yours, in secrets.yaml; and one in another file (the
        # cluster's Secrets are those): not the nodes' to manage here.
        sops.secrets.myapp_api_key = { };
        # (What the master declares once secrets.yaml has it: split-key.)
        sops.secrets.cluster_age_key = { };
        sops.secrets.elsewhere = {
          sopsFile = builtins.toFile "other.yaml" "x: y\n";
          format = "yaml";
          key = "x";
        };
      }
    ];
  };
  nodeSecrets = import ../../tools/nodes/node-secrets.nix {
    inherit lib;
    vars = { };
  };
  # What `nix eval .#nixosConfigurations --apply` returns for this lab.
  evaluated = import (builtins.toFile "apply.nix" nodeSecrets.apply) lab.nixosConfigurations;
  nodeJson = pkgs.writeText "node-secrets.json" (builtins.toJSON evaluated);
  inSecretsYaml =
    node:
    lib.attrNames (
      lib.filterAttrs (_: s: s.file == evaluated.${node}.default) evaluated.${node}.secrets
    );

  # The template's tools, with an encrypted node (the disk passphrase is the
  # tools': install, unlock, from the settings) and a cluster SSH key whose
  # private half the test has.
  otherTools = mkTools {
    vars = (import ../../template/vars.nix) // {
      clusterSshKey = lib.removeSuffix "\n" (builtins.readFile ../vm/install-test-key.pub);
      nodes.box = {
        hostname = "box";
        master = true;
        disk = "/dev/sda";
        tags = [ "homelab" ];
        encrypt = true;
      };
    };
    secretsData = templateSecretsData;
  };

  fakeUpgrade = pkgs.writeShellScript "fake-upgrade" ''echo "upgrade $*" >> "$HOME/upgrade.log"'';
  key = "SOPS_AGE_KEY_FILE=$HOME/.config/sops/age/keys.txt";
  dec = name: "sops -d --extract '[\"${name}\"]' secrets.yaml";
  pushed = ''[ "$(git rev-parse HEAD)" = "$(git --git-dir=../remote.git rev-parse main)" ]'';
  files = ''git show --format= --name-only HEAD | sort | tr '\n' ' ' '';
in
{
  # The nodes' secrets come from their config: sops.secrets for secrets.yaml.
  node-secrets-declared = expect "node-secrets-declared" [
    (is (lib.all (n: lib.elem n (inSecretsYaml "tmaster")) [
      "k3s_token"
      "user_password"
      "private_ssh_key"
      "ups_password"
      "tailscale_auth_key"
      "nas_password_alice"
      "myapp_api_key"
    ]) "the master's: the base ones, the UPS's, Tailscale's, the NAS user's and one of yours")
    (is (
      !lib.elem "nas_password_alice" (inSecretsYaml "tworker")
      && lib.elem "ups_password" (inSecretsYaml "tworker")
    ) "the worker's: not the NAS's (on the master), the UPS's (it watches it)")
    (is (
      !lib.elem "elsewhere" (inSecretsYaml "tmaster") && evaluated.tmaster.secrets ? elsewhere
    ) "a secret in another file isn't one of secrets.yaml's")
  ];

  tool-node-secrets = testLib.mkSandboxTest {
    name = "node-secrets";
    runtimeInputs = [
      tools.init
      tools.secrets
    ]
    ++ (with pkgs; [
      sops
      git
      yq-go
      openssh
      gnugrep
    ]);
    setup = ''
      cp -r ${../../template} repo && chmod -R u+w repo && cd repo
      git init -q -b main && git config user.email t@t && git config user.name t
      printf 'pw-test-1\npw-test-1\n' | nixlab-init >/dev/null
      # (The sandbox has no /usr/bin/env, for the leak guard init turned on.)
      sed -i "1s|.*|#!$(command -v bash)|" .githooks/pre-commit
      git add -A && git commit -qm init
      git init -q --bare ../remote.git && git remote add origin ../remote.git && git push -q -u origin main
      export ${key}
      export NIXLAB_NODE_SECRETS_JSON=${nodeJson}
    '';
    steps = [
      {
        desc = "list shows the nodes' secrets, set or missing, with the nodes that use them, and never a value";
        succeed = ''
          nixlab-secrets list > out
          grep -cE '^k3s_token +generated +set +tmaster tworker$' out >/dev/null
          grep -cE '^user_password +hashed +set ' out >/dev/null
          grep -cE '^ups_password +generated +MISSING +tmaster tworker$' out >/dev/null
          grep -cE '^nas_password_alice +generated +MISSING +tmaster$' out >/dev/null
          grep -cE '^tailscale_auth_key +external +MISSING ' out >/dev/null
          grep -cE '^myapp_api_key +external +MISSING ' out >/dev/null
          ! grep -c '^elsewhere ' out >/dev/null || exit 1
          ! grep -cF "$(${dec "k3s_token"})" out >/dev/null || exit 1
          ! grep -c 'PRIVATE KEY' out >/dev/null || exit 1
        '';
      }
      {
        desc = "a name the config doesn't declare is refused, saying so, and nothing changes";
        succeed = ''
          before=$(sha256sum secrets.yaml)
          ! printf v | nixlab-secrets set nosuch_secret 2>err >/dev/null || exit 1
          grep -c "your config doesn't declare it" err >/dev/null
          ! nixlab-secrets get nosuch_secret 2>err >/dev/null || exit 1
          grep -c "your config doesn't declare it" err >/dev/null
          [ "$(sha256sum secrets.yaml)" = "$before" ]
        '';
      }
      {
        desc = "set from stdin writes the value encrypted, never echoes it, commits exactly secrets.yaml and pushes";
        succeed = ''
          printf 'tskey-auth-SECRET123' | nixlab-secrets set tailscale_auth_key > out 2>&1
          ! grep -c SECRET123 out >/dev/null || exit 1
          ! grep -c SECRET123 secrets.yaml >/dev/null || exit 1
          [ "$(${dec "tailscale_auth_key"})" = tskey-auth-SECRET123 ]
          [ "$(git log -1 --format=%s)" = "Node secrets: set tailscale_auth_key" ]
          [ "$(${files})" = "secrets.yaml " ]
          ${pushed}
          grep -c 'tmaster) get it at their next upgrade' out >/dev/null
        '';
      }
      {
        desc = "get prints only the one asked for";
        succeed = ''
          [ "$(nixlab-secrets get tailscale_auth_key)" = tskey-auth-SECRET123 ]
          [ "$(nixlab-secrets get k3s_token)" = "$(${dec "k3s_token"})" ]
          [ "$(nixlab-secrets get k3s_token | wc -l)" = 1 ]
        '';
      }
      {
        desc = "sync generates only the missing ones that can be, leaves the rest, and commits them";
        succeed = ''
          k3s=$(${dec "k3s_token"}) ts=$(${dec "tailscale_auth_key"})
          nixlab-secrets sync > out 2>&1
          [[ "$(${dec "ups_password"})" =~ ^[0-9a-f]{32}$ ]]
          [[ "$(${dec "nas_password_alice"})" =~ ^[0-9a-f]{32}$ ]]
          [ "$(${dec "k3s_token"})" = "$k3s" ] && [ "$(${dec "tailscale_auth_key"})" = "$ts" ]
          ! ${dec "myapp_api_key"} >/dev/null 2>&1 || exit 1
          grep -c 'nixlab secrets set myapp_api_key' out >/dev/null
          [ "$(git log -1 --format=%s)" = "Node secrets: generate nas_password_alice ups_password" ]
          ${pushed}
          [ -z "$(git status --porcelain --untracked-files=no)" ]
        '';
      }
      {
        desc = "sync again: nothing to generate, no commit";
        succeed = ''
          head=$(git rev-parse HEAD)
          nixlab-secrets sync >/dev/null 2>&1
          [ "$(git rev-parse HEAD)" = "$head" ]
        '';
      }
      {
        desc = "--no-commit: secrets.yaml changes, nothing is committed, and it says what to commit";
        succeed = ''
          head=$(git rev-parse HEAD)
          printf 'other-key' | nixlab-secrets set myapp_api_key --no-commit > out 2>&1
          [ "$(git rev-parse HEAD)" = "$head" ]
          ! git diff --quiet -- secrets.yaml || exit 1
          grep -c 'Not committed (--no-commit)' out >/dev/null
          grep -c 'Once it.s pushed' out >/dev/null
          git checkout -q -- secrets.yaml
        '';
      }
      {
        desc = "set --generate on one that can't be generated is refused";
        succeed = "! nixlab-secrets set myapp_api_key --generate </dev/null 2>err && grep -c \"can't be generated\" err >/dev/null";
      }
      {
        desc = "the k3s token, already set, isn't replaced without --force (the cluster keeps the old one), and is with it";
        succeed = ''
          k3s=$(${dec "k3s_token"})
          ! nixlab-secrets set k3s_token --generate </dev/null 2>err >/dev/null || exit 1
          grep -c 'k3s token rotate' err >/dev/null
          [ "$(${dec "k3s_token"})" = "$k3s" ]
          nixlab-secrets set k3s_token --generate --force --no-commit </dev/null >/dev/null
          [ "$(${dec "k3s_token"})" != "$k3s" ]
          git checkout -q -- secrets.yaml
        '';
      }
      {
        desc = "user_password is stored hashed";
        succeed = ''
          printf 'new-pw-1' | nixlab-secrets set user_password --no-commit > out 2>&1
          ! grep -c new-pw-1 out >/dev/null || exit 1
          [[ "$(${dec "user_password"})" == '$6$'* ]]
          git checkout -q -- secrets.yaml
        '';
      }
      {
        desc = "private_ssh_key: a key that isn't clusterSshKey's private half is refused";
        succeed = ''
          ssh-keygen -q -t ed25519 -N "" -f ../other
          ! nixlab-secrets set private_ssh_key < ../other 2>err >/dev/null || exit 1
          grep -c "isn't the private half of clusterSshKey" err >/dev/null
          git diff --quiet -- secrets.yaml
        '';
      }
      {
        desc = "private_ssh_key: clusterSshKey's private half is set, byte for byte";
        succeed = ''
          ${lib.getExe otherTools.secrets} set private_ssh_key --no-commit < ${../vm/install-test-key} >/dev/null
          ${dec "private_ssh_key"} | cmp - ${../vm/install-test-key}
          git checkout -q -- secrets.yaml
        '';
      }
      {
        desc = "cluster_age_key is split-key's";
        succeed = "! printf v | nixlab-secrets set cluster_age_key 2>err && grep -c 'nixlab secrets split-key' err >/dev/null";
      }
      {
        desc = "--apply: once pushed, nixlab upgrade";
        succeed = ''
          printf 'tskey-auth-2' | NIXLAB_UPGRADE=${fakeUpgrade} nixlab-secrets set tailscale_auth_key --apply > out 2>&1
          ${pushed}
          grep -cx 'upgrade ' $HOME/upgrade.log >/dev/null
        '';
      }
      {
        desc = "the disk passphrase (an encrypted node): the tools', listed from the settings";
        succeed = ''
          ${lib.getExe otherTools.secrets} list > out
          grep -cE '^disk_encryption_passphrase +generated +MISSING +\(install, unlock: box\)$' out >/dev/null
        '';
      }
      {
        desc = "without the nodes' config (it doesn't evaluate), list says so and still lists the cluster's";
        succeed = ''
          NIXLAB_NODE_SECRETS_JSON= NIXLAB_NODES_FROM=/nonexistent#x nixlab-secrets list > out 2>/dev/null
          grep -c "couldn't read your nodes' config" out >/dev/null
          grep -cE '^pihole_password ' out >/dev/null
        '';
      }
    ];
  };
}
