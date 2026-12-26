# The lifecycle helpers (add-node, upgrade, status, doctor), for real in the
# build sandbox against a copy of the template: no machines, so SSH is a stub
# that fails (nothing reachable) and the install a stub that records its call.
{
  pkgs,
  mkTools,
  baseVars,
  testLib,
  tools,
}:

let
  # replace-node, built knowing the nodes add-node adds here (it reads them
  # from the build, not from vars.nix).
  replaceNode =
    (mkTools {
      vars = baseVars // {
        nodes =
          let
            node = name: master: address: {
              hostname = name;
              inherit master address;
              disk = if master then "/dev/nvme0n1" else "/dev/sda";
              tags = [
                "homelab"
                (if master then "master" else "worker")
              ];
            };
          in
          {
            box = node "box" true "192.168.1.30";
            w1 = node "w1" false "192.168.1.40";
            e1 = node "e1" false "192.168.1.50" // {
              encrypt = true;
            };
          };
      };
    }).replace-node;
  failingSsh = pkgs.writeShellScriptBin "fake-ssh" "exit 255";
  # Records each command and succeeds with no output (replace-node).
  recordingSsh = pkgs.writeShellScriptBin "fake-ssh" ''
    set -- "''${@:1:$#-1}" "$(${testLib.sshCommand} "''${@: -1}")"
    echo "$@" >> "$HOME/ssh.log"; cat >/dev/null
  '';
  # Records its call, and writes the hardware config the real one reads off
  # the machine.
  install = pkgs.writeShellScriptBin "fake-install" ''
    echo "install $*" > "$HOME/install.log"
    mkdir -p "hosts/$1" && echo "{ }" > "hosts/$1/hardware-configuration.nix"
  '';
in
{
  tool-lifecycle = testLib.mkSandboxTest {
    name = "lifecycle";
    runtimeInputs =
      (with tools; [
        init
        add-node
        upgrade
        status
        doctor
      ])
      ++ [ replaceNode ]
      ++ (with pkgs; [
        sops
        git
        nix
      ]);
    setup = ''
      cp -r ${../../template} repo && chmod -R u+w repo && cd repo
      git init -q && git add -A
      printf 'pw-test-1\npw-test-1\n' | nixlab-init >/dev/null
      # (The sandbox has no /usr/bin/env, for the leak guard nixlab-init turned on.)
      sed -i "1s|.*|#!$(command -v bash)|" .githooks/pre-commit
      # Committed (the tools leave files with changes of yours alone), with
      # something staged since (they leave that alone too).
      git add -A && git -c user.name=t -c user.email=t@t commit -qm init
      echo "# staged" >> flake.nix && git add flake.nix
      export NIXLAB_SSH=${failingSsh}/bin/fake-ssh NIXLAB_INSTALL=${install}/bin/fake-install
    '';
    steps = [
      {
        desc = "add-node --dry-run shows the entry and changes nothing";
        succeed = "nixlab-add-node pi root@192.168.1.31 --dry-run | grep -c 'pi = { hostname = \"pi\"; master = false; disk = \"/dev/sda\"; tags = \\[ \"homelab\" \"worker\" \\]; address = \"192.168.1.31\"; };' >/dev/null && ! grep -q 'hostname = \"pi\"' vars.nix";
      }
      {
        desc = "add-node adds it to vars.nix, then installs it";
        succeed = "nixlab-add-node box root@192.168.1.30 --master --disk /dev/nvme0n1 --yes > add.out && grep -c 'box = { hostname = \"box\"; master = true; disk = \"/dev/nvme0n1\"; tags = \\[ \"homelab\" \"master\" \\]; address = \"192.168.1.30\"; };' vars.nix >/dev/null && grep -qx 'install box root@192.168.1.30 --yes --no-commit' $HOME/install.log";
      }
      {
        desc = "vars.nix still evaluates, with the new node";
        succeed = "[ \"$(nix-instantiate --eval -E '(import ./vars.nix).nodes.box.address' 2>/dev/null)\" = '\"192.168.1.30\"' ]";
      }
      {
        desc = "add-node committed the entry and the hardware config, nothing else you staged (as nixlab: git has no identity here)";
        succeed = ''
          [ "$(git log -1 --format='%s %an')" = "nodes: add box nixlab" ]
          [ "$(git show --format= --name-only HEAD | sort | tr '\n' ' ')" = "hosts/box/hardware-configuration.nix vars.nix " ]
          git diff --cached --name-only | grep -cx flake.nix >/dev/null
        '';
      }
      {
        desc = "without a remote it says so and how to push, and keeps the commit";
        succeed = "grep -c 'Not pushed: this repository has no remote yet' add.out >/dev/null && grep -c 'gh repo create' add.out >/dev/null";
      }
      {
        desc = "add-node --no-commit leaves its changes uncommitted";
        succeed = ''
          nixlab-add-node pi root@192.168.1.31 --yes --no-commit > out.txt
          [ "$(git log -1 --format=%s)" = "nodes: add box" ]
          grep -c 'Not committed (--no-commit)' out.txt >/dev/null
          git diff --cached --name-only | grep -cx vars.nix >/dev/null
          sed -i '/hostname = "pi"/d' vars.nix
          rm -r hosts/pi
          git add vars.nix
          git diff --quiet HEAD -- vars.nix
        '';
      }
      {
        desc = "add-node refuses a bad name";
        fail = "nixlab-add-node 'Bad Name' root@1.2.3.4 --dry-run >/dev/null 2>&1";
      }
      {
        desc = "replace-node --dry-run lists the steps and changes nothing";
        succeed = ''
          nixlab-add-node w1 root@192.168.1.40 --yes >/dev/null
          nixlab-replace-node w1 w2 root@192.168.1.41 --dry-run > out.txt
          grep -c 'drain w1 (on 192.168.1.30)' out.txt >/dev/null
          grep -c 'install w2 root@192.168.1.41' out.txt >/dev/null
          grep -q 'w1 = { hostname' vars.nix && ! grep -q 'w2 = { hostname' vars.nix
        '';
      }
      {
        desc = "replace-node gives the new machine the old one's role, installs it, and forgets the old node";
        succeed = ''
            : > $HOME/ssh.log
            NIXLAB_SSH=${recordingSsh}/bin/fake-ssh nixlab-replace-node w1 w2 root@192.168.1.41 --yes --no-wait >/dev/null
            grep -c 'w2 = { hostname = "w2"; master = false; disk = "/dev/sda"; tags = \[ "homelab" "worker" \]; address = "192.168.1.41"; };' vars.nix >/dev/null
          if grep -q 'w1 = { hostname' vars.nix; then exit 1; fi
            grep -qx 'install w2 root@192.168.1.41 --yes --no-commit' $HOME/install.log
            grep -c '@192.168.1.30 KUBECONFIG=/etc/rancher/k3s/k3s.yaml kubectl drain w1 --ignore-daemonsets --delete-emptydir-data' $HOME/ssh.log >/dev/null
            grep -c '@192.168.1.30 KUBECONFIG=/etc/rancher/k3s/k3s.yaml kubectl delete node w1' $HOME/ssh.log >/dev/null
            [ "$(nix-instantiate --eval -E '(import ./vars.nix).nodes.w2.address' 2>/dev/null)" = '"192.168.1.41"' ]
            [ "$(git log -1 --format=%s)" = "nodes: replace w1 with w2" ]
            git diff --quiet HEAD -- vars.nix hosts/w2
        '';
      }
      {
        desc = "replace-node keeps the old node's other settings (an encrypted disk stays encrypted)";
        succeed = ''
          nixlab-add-node e1 root@192.168.1.50 --yes >/dev/null
          sed -i 's|e1 = { hostname = "e1";|e1 = { hostname = "e1"; encrypt = true;|' vars.nix
          NIXLAB_SSH=${recordingSsh}/bin/fake-ssh nixlab-replace-node e1 e2 root@192.168.1.51 --yes --no-wait >/dev/null
          [ "$(nix-instantiate --eval -E '(import ./vars.nix).nodes.e2.encrypt' 2>/dev/null)" = true ]
          [ "$(nix-instantiate --eval -E '(import ./vars.nix).nodes.e2.address' 2>/dev/null)" = '"192.168.1.51"' ]
        '';
      }
      {
        desc = "replace-node refuses an unknown node, and a new name that's taken";
        succeed = ''
          if nixlab-replace-node nope w3 root@192.168.1.42 --dry-run >/dev/null 2>err.txt; then exit 1; fi
          grep -c "nope isn't a node" err.txt >/dev/null
          # (The nodes it was built with: box, w1, e1.)
          if nixlab-replace-node w1 box root@192.168.1.42 --dry-run >/dev/null 2>err.txt; then exit 1; fi
          grep -c 'box is already in' err.txt >/dev/null
          if nixlab-replace-node box w3 root@192.168.1.42 --dry-run >/dev/null 2>err.txt; then exit 1; fi
          grep -c 'box is the only master' err.txt >/dev/null
        '';
      }
      {
        desc = "doctor: keys and secrets are fine after init";
        succeed = "nixlab-doctor > doctor.txt 2>&1 || [ $? = 1 ]; grep -c 'age key (' doctor.txt >/dev/null && grep -c '.sops.yaml encrypts for it' doctor.txt >/dev/null && grep -c 'secrets.yaml decrypts' doctor.txt >/dev/null";
      }
      {
        # init alone leaves exactly one recipient and no confirmed backup
        # (it never ran in a terminal here): doctor says so
        # (docs/secrets.md: "Don't lose your key").
        desc = "doctor: no second recipient or confirmed backup yet, so that's the only Keys/Secrets/Leaks problem";
        succeed = "grep -c 'losing the age key would lose secrets.yaml and its backups for good' doctor.txt >/dev/null && [ \"$(sed -n '/^Keys/,/^Configuration/p' doctor.txt | grep -c '✗')\" = 1 ]";
      }
      {
        desc = "doctor: the template's placeholder SSH key and example domain are flagged, with the fix";
        succeed = "grep -c 'clusterSshKey is still the template.s placeholder' doctor.txt >/dev/null && grep -c 'domain is still the template.s example' doctor.txt >/dev/null && grep -c 'fix: put your SSH public key' doctor.txt >/dev/null";
      }
      {
        desc = "doctor: what's wrong comes with how to fix it (offline: the repo can't be reached)";
        succeed = "grep -c 'gitRepository isn.t reachable' doctor.txt >/dev/null && grep -c 'fix: push this repo there' doctor.txt >/dev/null";
      }
      {
        desc = "init turned the leak guard on";
        succeed = "[ \"$(git config core.hooksPath)\" = .githooks ]";
      }
      {
        desc = "the leak guard refuses a private key, an age key, an .env file and a plain Secret";
        succeed = ''
            git config user.email t@t
            git config user.name t
            # The sandbox has no /usr/bin/env (real systems do).
            sed -i "1s|.*|#!$(command -v bash)|" .githooks/pre-commit
            printf -- '-----BEGIN OPENSSH PRIVATE KEY-----\nabc\n' > key.pem; git add key.pem
          if git commit -qm leak 2>err.txt; then exit 1; fi
          grep -c 'a private key in plain text' err.txt >/dev/null
            git reset -q key.pem
            echo 'AGE-SECRET-KEY-1ABC' > keys.txt; git add keys.txt
          if git commit -qm leak 2>err.txt; then exit 1; fi
          grep -c 'an age secret key' err.txt >/dev/null
            git reset -q keys.txt
            echo 'PASSWORD=x' > .env; git add -f .env
          if git commit -qm leak 2>err.txt; then exit 1; fi
          grep -c 'an .env file' err.txt >/dev/null
            git reset -q .env
            printf 'apiVersion: v1\nkind: Secret\nstringData:\n  password: x\n' > apps/secret.yaml; git add apps/secret.yaml
          if git commit -qm leak 2>err.txt; then exit 1; fi
          grep -c 'a Kubernetes Secret in plain text' err.txt >/dev/null
            git reset -q apps/secret.yaml
            # Staged, then deleted from the working tree: what's staged is what
            # would be committed.
            printf -- '-----BEGIN OPENSSH PRIVATE KEY-----\nabc\n' > gone.pem; git add gone.pem; rm gone.pem
          if git commit -qm leak 2>err.txt; then exit 1; fi
          grep -c 'gone.pem: a private key in plain text' err.txt >/dev/null
            git reset -q -- gone.pem
            # A non-ASCII name (git quotes it unless asked not to).
            printf -- '-----BEGIN OPENSSH PRIVATE KEY-----\nabc\n' > 'ключ.pem'; git add 'ключ.pem'
          if git commit -qm leak 2>err.txt; then exit 1; fi
          grep -c 'ключ.pem: a private key in plain text' err.txt >/dev/null
            git reset -q 'ключ.pem'; rm 'ключ.pem'
        '';
      }
      {
        desc = "...and lets an ordinary commit through";
        succeed = "rm -f key.pem keys.txt .env apps/secret.yaml && echo '# note' >> vars.nix && git add vars.nix && git commit -qm ok";
      }
      {
        desc = "doctor reports the leak guard and a clean repository";
        succeed = "nixlab-doctor > doctor2.txt 2>&1 || [ $? = 1 ]; grep -c 'no secrets in plain text in the repository' doctor2.txt >/dev/null && grep -c 'the leak guard runs on every commit' doctor2.txt >/dev/null";
      }
      {
        desc = "status: unreachable machines are shown, not hidden";
        succeed = "if nixlab-status > status.txt 2>&1; then exit 1; fi; grep -cE 'No master answered|No masters in vars.nix' status.txt >/dev/null";
      }
    ];
  };
}
