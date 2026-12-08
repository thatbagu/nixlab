# The commands for the machines: install (encrypted, refusing the template's
# key), pairing, upgrades without Kubernetes, and nodes named apart from
# their hostnames. Their bigger suites have files of their own: install.nix,
# unlock.nix, reinstall.nix (tests/unit/).
{
  baseVars,
  is,
  lib,
  master,
  mkTools,
  pkgs,
  renamedNodes,
  templateSecretsData,
  templateVars,
  testLib,
  tools,
  variants,
}:

testLib.withFishLogin [ "tool-upgrade-no-kubernetes" ] {
  # The template's placeholder SSH key: install refuses, before touching anything.
  tool-install-placeholder-key = testLib.mkSandboxTest {
    name = "install-placeholder-key";
    runtimeInputs = [
      (mkTools {
        vars = baseVars // {
          inherit (templateVars) clusterSshKey;
        };
      }).install
    ];
    setup = "mkdir repo && cd repo && touch flake.nix vars.nix";
    steps = [
      {
        desc = "install refuses the placeholder key, and says how to fix it";
        succeed = "if nixlab-install tmaster root@10.0.0.9 --dry-run 2> err; then exit 1; fi; grep -c \"still the template's placeholder\" err >/dev/null && grep -c 'id_ed25519.pub' err >/dev/null";
      }
    ];
  };

  # An encrypted node: the passphrase from secrets.yaml formats the disk.
  tool-install-encrypted = testLib.mkSandboxTest {
    name = "install-encrypted";
    runtimeInputs = [
      (mkTools { vars = lib.recursiveUpdate baseVars { nodes.tworker.encrypt = true; }; }).install
    ]
    ++ (with pkgs; [
      age
      sops
    ]);
    setup = ''
      mkdir repo && cd repo && touch flake.nix vars.nix
      mkdir -p $HOME/.config/sops/age && age-keygen -o $HOME/.config/sops/age/keys.txt 2>/dev/null
    '';
    steps = [
      {
        desc = "no recovery passphrase in secrets.yaml: refused";
        fail = "nixlab-install tworker root@10.0.0.9 --dry-run >/dev/null 2>&1";
      }
      {
        desc = "with one";
        succeed = "printf 'disk_encryption_passphrase: test-passphrase\\n' | sops -e --age \"$(age-keygen -y $HOME/.config/sops/age/keys.txt)\" --input-type yaml --output-type yaml /dev/stdin > secrets.yaml";
      }
      {
        desc = "it formats the disk with it (only in the installer's /tmp)";
        succeed = "nixlab-install tworker root@10.0.0.9 --dry-run | grep -c -- '--disk-encryption-keys /tmp/disk.key ' >/dev/null";
      }
      {
        desc = "and enrolls the TPM before rebooting";
        succeed = "nixlab-install tworker root@10.0.0.9 --dry-run | grep -c 'TPM enrolled to unlock it' >/dev/null";
      }
      {
        desc = "an unencrypted node doesn't need a passphrase";
        succeed = "out=$(nixlab-install tmaster root@10.0.0.9 --dry-run); grep -c -- '--target-host root@10.0.0.9' <<<\"$out\" >/dev/null; [ \"$(grep -c -- --disk-encryption-keys <<<\"$out\")\" = 0 ]";
      }
    ];
  };

  # nixlab pair against an address with no SSH: it says so at once, with
  # ssh's error, instead of "a wrong code" and a wait; it never touches
  # known_hosts (the installer's host key is new each boot).
  tool-pair-unreachable = testLib.mkSandboxTest {
    name = "pair-unreachable";
    runtimeInputs = [
      (mkTools { vars = baseVars; }).pair
      pkgs.openssh
      pkgs.coreutils
    ];
    setup = ''
      mkdir -p repo "$HOME/.ssh" && cd repo && touch flake.nix vars.nix
      ssh-keygen -q -t ed25519 -N "" -f "$HOME/.ssh/nixlab-cluster"
    '';
    steps = [
      {
        desc = "pair: no SSH at the address is said as it is, not as a wrong code";
        timeout = 30;
        succeed = "! NIXLAB_PAIRING_CODE=123456 timeout 25 nixlab-pair 127.0.0.1 </dev/null 2>err && grep -q \"Couldn't reach 127.0.0.1\" err && grep -q 'Connection refused' err && ! grep -q 'wrong code' err && ! test -e $HOME/.ssh/known_hosts";
      }
    ];
  };

  # nixlab upgrade without Kubernetes: no kubectl to ask whether a node is
  # Ready, so it waits for the node to be back over SSH, booted and done
  # upgrading (it waited 20 minutes for kubectl, then stopped). And each
  # way a node upgrades, read from the node: the nightly upgrade started,
  # autoUpgrade off switched with nixos-rebuild, continuous deploys left to
  # comin (asked to fetch, its record of the deploy waited for).
  tool-upgrade-no-kubernetes = testLib.mkSandboxTest {
    name = "upgrade-no-kubernetes";
    runtimeInputs = [
      (mkTools { vars = lib.recursiveUpdate baseVars variants.no-kubernetes-multi.overrides; }).upgrade
      pkgs.git
    ];
    setup = ''
      # main of gitRepository: a local repository standing in for it.
      git init -q --bare -b main remote.git
      git clone -q remote.git work 2>/dev/null
      git -C work -c user.name=t -c user.email=t@t commit -q --allow-empty -m lab
      git -C work push -q origin main 2>/dev/null
      git -C work rev-parse HEAD > $HOME/main
      echo "$PWD/work" > $HOME/workdir
      git config --global url."$PWD/remote.git".insteadOf ${baseVars.gitRepository}
      mkdir repo && cd repo && touch flake.nix vars.nix
      # Answers the readiness probe (the first time: still booting), how
      # the node upgrades ($HOME/mode, else nightly) and comin's record of
      # its deploys (main's commit, $HOME/result or done, once fetched),
      # and records every command.
      cat > fake-ssh <<'EOF'
      #!/bin/sh
      for a; do last=$a; done
      last=$(${testLib.sshCommand} "$last")
      echo "$last" >> "$HOME/ssh.log"
      case $last in
        *"systemctl cat nixos-upgrade.service"*) cat "$HOME/mode" 2>/dev/null || echo nightly ;;
        *"comin fetch"*)
          touch "$HOME/fetched"
          # main moves on meanwhile ($HOME/moved): comin deploys the newer commit.
          if [ -e "$HOME/moved" ]; then
            w=$(cat "$HOME/workdir")
            git -C "$w" -c user.name=t -c user.email=t@t commit -q --allow-empty -m next
            git -C "$w" push -q origin main 2>/dev/null
            git -C "$w" rev-parse HEAD > "$HOME/main"
          fi ;;
        *"/var/lib/nixlab/deployed"*)
          if [ -e "$HOME/fetched" ]; then echo "$(cat "$HOME/main") $(cat "$HOME/result" 2>/dev/null || echo done)"; fi ;;
        *is-system-running*)
          if [ -e "$HOME/booted" ]; then echo "inactive running"; else touch "$HOME/booted"; echo "inactive starting"; fi ;;
        *"-p Result"*) echo success ;;
      esac
      EOF
      chmod +x fake-ssh
      export NIXLAB_SSH=$PWD/fake-ssh NIXLAB_POLL=0
    '';
    steps = [
      {
        desc = "upgrade waits for each node to be back over SSH, never asks kubectl";
        timeout = 120;
        succeed = "nixlab-upgrade > out 2>&1 && [ \"$(grep -c 'success - back' out)\" = 2 ] && ! grep -q kubectl $HOME/ssh.log && grep -q 'sudo systemctl start nixos-upgrade.service' $HOME/ssh.log";
      }
      {
        # It used to stop and point at colmena.
        desc = "autoUpgrade off: the node builds main and switches with nixos-rebuild";
        timeout = 120;
        succeed = ''
          echo off > $HOME/mode && rm $HOME/ssh.log
          nixlab-upgrade tworker > out 2>&1 || { cat out; exit 1; }
          grep -F 'tworker has no automatic upgrades' out
          grep -F 'switched - back' out
          grep -F "sudo nixos-rebuild switch --refresh --flake 'git+" $HOME/ssh.log | grep -F "?ref=main#tworker'"
          if grep -qE 'systemctl start nixos-upgrade|comin fetch' $HOME/ssh.log; then exit 1; fi
        '';
      }
      {
        desc = "continuous deploys: comin is asked to fetch, and its deploy of main's commit waited for; never nixos-rebuild";
        timeout = 120;
        succeed = ''
          echo continuous > $HOME/mode && rm $HOME/ssh.log
          nixlab-upgrade tworker > out 2>&1 || { cat out; exit 1; }
          main=$(cut -c1-7 $HOME/main)
          grep -F "asking comin to fetch main ($main)" out
          grep -F "deployed $main - back" out
          grep -qx 'sudo comin fetch >/dev/null' $HOME/ssh.log
          grep -q /var/lib/nixlab/deployed $HOME/ssh.log
          if grep -qE 'nixos-rebuild|systemctl start nixos-upgrade' $HOME/ssh.log; then exit 1; fi
        '';
      }
      {
        desc = "continuous deploys: main moving meanwhile counts too (comin deploys the newer commit)";
        timeout = 120;
        succeed = ''
          touch $HOME/moved && rm $HOME/fetched $HOME/ssh.log
          old=$(cut -c1-7 $HOME/main)
          nixlab-upgrade tworker > out 2>&1 || { cat out; exit 1; }
          new=$(cut -c1-7 $HOME/main)
          [ "$old" != "$new" ]
          grep -F "asking comin to fetch main ($old)" out
          grep -F "deployed $new - back" out
          rm $HOME/moved
        '';
      }
      {
        desc = "continuous deploys: a failed deploy stops the rollout, saying comin kept its last good system";
        timeout = 120;
        succeed = ''
          echo failed > $HOME/result && rm $HOME/fetched
          if nixlab-upgrade > out 2>&1; then cat out; exit 1; fi
          grep -F "comin couldn't deploy" out
          grep -F 'stays on its last good system' out
          [ "$(grep -c '^==> ' out)" = 1 ]
        '';
      }
    ];
  };

  # The template's example names nodes apart from their hostnames, and a
  # node may get encrypt = true after init ran: the tools take either name,
  # and a rerun of init adds the disk passphrase.
  tool-node-names =
    let
      renamed = mkTools {
        secretsData = templateSecretsData;
        vars = baseVars // {
          nodes = renamedNodes.replace.nodes // {
            master = renamedNodes.replace.nodes.master // {
              wakeOnLan = {
                interface = "enp1s0";
                mac = "aa:bb:cc:dd:ee:ff";
              };
            };
          };
        };
      };
    in
    testLib.mkSandboxTest {
      name = "node-names";
      runtimeInputs = [
        tools.init
        renamed.unlock
        renamed.install
        renamed.reinstall
        renamed.wake
        pkgs.sops
      ];
      setup = "cp -r ${../../template} repo && chmod -R u+w repo && cd repo";
      steps = [
        {
          desc = "init, before any node is encrypted";
          succeed = "printf 'pw-test-1\\npw-test-1\\n' | nixlab-init >/dev/null";
        }
        {
          desc = "no disk passphrase yet";
          fail = "SOPS_AGE_KEY_FILE=$HOME/.config/sops/age/keys.txt sops -d --extract '[\"disk_encryption_passphrase\"]' secrets.yaml >/dev/null 2>&1";
        }
        {
          desc = "a rerun of init, now with an encrypted node, adds it";
          succeed = "${renamed.init}/bin/nixlab-init </dev/null | grep -c 'added disk_encryption_passphrase' >/dev/null && SOPS_AGE_KEY_FILE=$HOME/.config/sops/age/keys.txt sops -d --extract '[\"disk_encryption_passphrase\"]' secrets.yaml | grep -cE '^[0-9a-f]{64}$' >/dev/null";
        }
        {
          desc = "unlock takes the hostname";
          succeed = "nixlab-unlock mymaster --dry-run | grep -c \"master's boot stage\" >/dev/null";
        }
        {
          desc = "install takes the hostname";
          succeed = "nixlab-install mymaster root@192.0.2.1 --dry-run | grep -c 'repo#master ' >/dev/null";
        }
        {
          desc = "reinstall takes the hostname (the only master: refused without --new-cluster)";
          succeed = "! nixlab-reinstall mymaster --dry-run 2>err && grep -c 'only master' err >/dev/null";
        }
        {
          desc = "wake takes the hostname";
          succeed = "out=$(nixlab-wake mymaster 2>&1 || true); [ \"$(grep -c 'no wakeOnLan' <<<\"$out\")\" = 0 ]";
        }
        {
          desc = "wake refuses a node without wakeOnLan, saying so";
          succeed = "if nixlab-wake worker1 2>err; then exit 1; fi; grep -c 'worker1: no wakeOnLan in vars.nix' err >/dev/null";
        }
      ];
    };
}
