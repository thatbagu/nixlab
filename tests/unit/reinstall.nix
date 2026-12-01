# nix run .#reinstall, without a node to reinstall: it must refuse what it
# can't do (the only master), and plan the right steps. The installer image is
# a stub here; the real one is tools/installer-image.nix.
{
  lib,
  pkgs,
  mkTools,
  baseVars,
  testLib,
}:

let
  # The installer image, a stub: the real one is big.
  installerStub =
    pkgs.runCommand "installer-stub" { }
      "mkdir $out && touch $out/bzImage $out/initrd && echo init=/stub > $out/cmdline";
  inherit
    (
      (mkTools {
        vars = baseVars;
        installerImage = installerStub;
      })
    )
    reinstall
    ;
in
{
  tool-reinstall = testLib.mkSandboxTest {
    name = "reinstall";
    runtimeInputs = [
      reinstall
    ];
    setup = ''
      mkdir repo && cd repo && touch flake.nix vars.nix
    '';
    steps = [
      {
        desc = "no node, the usage";
        fail = "nixlab-reinstall >/dev/null 2>&1";
      }
      {
        desc = "an unknown node is refused";
        fail = "nixlab-reinstall nosuchnode --dry-run >/dev/null 2>&1";
      }
      {
        desc = "an unknown option is refused";
        fail = "nixlab-reinstall tworker --force >/dev/null 2>&1";
      }
      {
        desc = "--new-cluster on a worker is refused (it would roll the live cluster's data back)";
        succeed = "! nixlab-reinstall tworker --new-cluster --dry-run 2>err && grep -c 'is for reinstalling the only master' err >/dev/null";
      }
      {
        desc = "the only master is refused (it would start a new cluster), pointing to --new-cluster";
        succeed = "! nixlab-reinstall tmaster --dry-run 2>err && grep -c 'only master' err >/dev/null && grep -c -- '--new-cluster' err >/dev/null";
      }
      {
        desc = "with --new-cluster: the workers forget the old cluster's certificates and join the new one";
        succeed = "nixlab-reinstall tmaster --new-cluster --dry-run | grep -c 'workers (tworker) forget the old one.s certificates' >/dev/null";
      }
      {
        desc = "without per-app backups, it says the apps come back empty (and plans no restore)";
        succeed = "out=$(nixlab-reinstall tmaster --new-cluster --dry-run) && grep -c 'come back empty' <<<\"$out\" >/dev/null && ! grep -c 'restore-all' <<<\"$out\" >/dev/null";
      }
      {
        desc = "a worker: installer onto its disk, GRUB once, install without kexec";
        succeed = "out=$(nixlab-reinstall tworker --dry-run) && grep -c '/persist/nixlab-installer' <<<\"$out\" >/dev/null && grep -c 'one-time GRUB entry' <<<\"$out\" >/dev/null && grep -c -- '--phases disko,install,reboot' <<<\"$out\" >/dev/null";
      }
      {
        desc = "an encrypted node (GRUB can't read its /persist) gets its installer over the network from another node";
        succeed = "nixlab-reinstall tworker --dry-run | grep -c 'iPXE on its boot partition fetches the installer over HTTP from tmaster' >/dev/null";
      }
      {
        desc = "then its old Longhorn disk is forgotten, on the master";
        succeed = "nixlab-reinstall tworker --dry-run | grep -c 'on tmaster: nixlab-longhorn-reset-node tworker' >/dev/null";
      }
      {
        desc = "without stableNodePasswords, its k3s node password is forgotten so it can rejoin";
        succeed = "nixlab-reinstall tworker --dry-run | grep -c 'forget tworker.s k3s node password on tmaster' >/dev/null";
      }
    ];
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
        installerImage = installerStub;
      }).reinstall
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
}
