# The commands for the machines: install (plain, encrypted, refusing the
# template's key), pairing, upgrades, unlocking, reinstalling, and nodes
# named apart from their hostnames.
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

{
  # The install tool (with the test nodes: the template has none yet).
  tool-install = import ../install.nix {
    inherit pkgs testLib;
    inherit ((mkTools { vars = baseVars; })) install;
  };

  # The template's placeholder SSH key: install refuses, before touching anything.
  tool-install-placeholder-key = testLib.mkSandboxTest {
    name = "install-placeholder-key";
    runtimeInputs = [
      (mkTools {
        vars = baseVars // {
          inherit (templateVars) clusterSshKey;
        };
      }).install
      pkgs.gnugrep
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
      gnugrep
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
      pkgs.gnugrep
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
  # upgrading (it waited 20 minutes for kubectl, then stopped).
  tool-upgrade-no-kubernetes = testLib.mkSandboxTest {
    name = "upgrade-no-kubernetes";
    runtimeInputs = [
      (mkTools { vars = lib.recursiveUpdate baseVars variants.no-kubernetes-multi.overrides; }).upgrade
      pkgs.gnugrep
    ];
    setup = ''
      mkdir repo && cd repo && touch flake.nix vars.nix
      # Answers the readiness probe (the first time: still booting) and
      # records every command.
      cat > fake-ssh <<'EOF'
      #!/bin/sh
      for a; do last=$a; done
      echo "$last" >> "$HOME/ssh.log"
      case $last in
        *is-system-running*)
          if [ -e "$HOME/booted" ]; then echo "inactive running"; else touch "$HOME/booted"; echo "inactive starting"; fi ;;
        *"-p Result"*) echo success ;;
      esac
      EOF
      chmod +x fake-ssh
    '';
    steps = [
      {
        desc = "upgrade waits for each node to be back over SSH, never asks kubectl";
        timeout = 120;
        succeed = "NIXLAB_SSH=$PWD/fake-ssh nixlab-upgrade > out 2>&1 && [ \"$(grep -c 'success - back' out)\" = 2 ] && ! grep -q kubectl $HOME/ssh.log && grep -q 'sudo systemctl start nixos-upgrade.service' $HOME/ssh.log";
      }
    ];
  };

  # Remote unlock of an encrypted node (tmaster encrypted here).
  tool-unlock = import ../unlock.nix {
    inherit pkgs testLib;
    inherit ((mkTools { vars = lib.recursiveUpdate baseVars { nodes.tmaster.encrypt = true; }; }))
      unlock
      ;
  };

  # The remote reinstall (a stub installer image: the real one is big), with
  # tworker encrypted; and of a lab whose only node is encrypted.
  tool-reinstall =
    let
      installerImage =
        pkgs.runCommand "installer-stub" { }
          "mkdir $out && touch $out/bzImage $out/initrd && echo init=/stub > $out/cmdline";
    in
    import ../reinstall.nix {
      inherit pkgs testLib;
      inherit
        (mkTools {
          vars = lib.recursiveUpdate baseVars { nodes.tworker.encrypt = true; };
          inherit installerImage;
        })
        reinstall
        ;
      reinstallAlone =
        (mkTools {
          vars = baseVars // {
            nodes.tmaster = baseVars.nodes.tmaster // {
              encrypt = true;
            };
          };
          inherit installerImage;
        }).reinstall;
    };

  # --new-cluster with per-app backups: back everything up first, restore it
  # into the new cluster as of then.
  tool-reinstall-new-cluster = testLib.mkSandboxTest {
    name = "reinstall-new-cluster";
    runtimeInputs = [
      (mkTools {
        vars = lib.recursiveUpdate baseVars {
          backups = {
            target = "s3://homelab-backup@auto/longhorn";
            s3Endpoint = "https://r2.example.com";
            apps.enable = true;
          };
        };
        installerImage =
          pkgs.runCommand "installer-stub" { }
            "mkdir $out && touch $out/bzImage $out/initrd && echo init=/stub > $out/cmdline";
      }).reinstall
      pkgs.gnugrep
    ];
    setup = "mkdir repo && cd repo && touch flake.nix vars.nix";
    steps = [
      {
        desc = "every volume is backed up before the old cluster goes, fresh database dumps included";
        succeed = "nixlab-reinstall tmaster --new-cluster --dry-run | grep -c 'back up every volume now (per-app backups, and fresh dumps of the databases' >/dev/null";
      }
      {
        desc = "and restored into the new cluster as of that time (its first backups are of empty volumes)";
        succeed = "nixlab-reinstall tmaster --new-cluster --dry-run | grep -c 'nixlab-restore-all --as-of' >/dev/null";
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
        pkgs.gnugrep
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
