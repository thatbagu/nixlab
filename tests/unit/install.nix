# nix run .#install, without a machine to install (the VM test vm-install does
# a real one): it must refuse what it can't do, and run nixos-anywhere with the
# right arguments.
{
  mkTools,
  baseVars,
  testLib,
}:

let
  # With the test nodes: the template has none yet.
  inherit ((mkTools { vars = baseVars; })) install;
in
{
  tool-install = testLib.mkSandboxTest {
    name = "install";
    runtimeInputs = [
      install
    ];
    setup = ''
      mkdir repo && cd repo && touch flake.nix vars.nix
      mkdir -p $HOME/.config/sops/age && echo AGE-SECRET-KEY-TEST > $HOME/.config/sops/age/keys.txt
    '';
    steps = [
      {
        desc = "an unknown node is refused";
        fail = "nixlab-install nosuchnode root@10.0.0.9 --dry-run >/dev/null 2>&1";
      }
      {
        desc = "no age key, no install";
        fail = "SOPS_AGE_KEY_FILE=/nonexistent nixlab-install tmaster root@10.0.0.9 --dry-run >/dev/null 2>&1";
      }
      {
        # Cancelled. is printed, and the tool exits, right after the answer is
        # read: nothing after it ran. (Were nixos-anywhere run, the option it
        # doesn't know stops it at once, with more output; the timeout is in
        # case it doesn't.)
        desc = "a wrong confirmation cancels before anything runs";
        succeed = "if echo nope | timeout 60 nixlab-install tmaster root@10.0.0.9 --not-a-nixos-anywhere-option >out 2>&1; then exit 1; fi; grep -c 'This ERASES /dev/vda on root@10.0.0.9' out >/dev/null; [ \"$(tail -n 1 out)\" = Cancelled. ]";
      }
      {
        desc = "the flake is the repo (path:, so new files count) and the node";
        succeed = "nixlab-install tmaster root@10.0.0.9 --dry-run | grep -c -- \"--flake path:$PWD#tmaster\" >/dev/null";
      }
      {
        desc = "the age key goes along, and the target is passed on";
        succeed = "nixlab-install tmaster root@10.0.0.9 --dry-run | tr -d '\\\\' | grep -cE -- '--target-host root@10\\.0\\.0\\.9 --phases kexec,disko,install --extra-files ' >/dev/null";
      }
      {
        desc = "the reboot waits until after nixos-anywhere (and the TPM enrollment)";
        succeed = "nixlab-install tmaster root@10.0.0.9 --dry-run | grep -c 'then the machine reboots' >/dev/null";
      }
      {
        desc = "phases you choose are kept (without a reboot, none happens)";
        succeed = "out=$(nixlab-install tmaster root@10.0.0.9 --dry-run --phases disko,install | tr -d '\\\\') && grep -c -- '--phases disko,install ' <<<\"$out\" >/dev/null && ! grep -c 'reboots' <<<\"$out\" >/dev/null";
      }
      {
        desc = "no hardware config yet: it's read from the machine";
        succeed = "nixlab-install tmaster root@10.0.0.9 --dry-run | grep -c -- '--generate-hardware-config nixos-generate-config hosts/tmaster/hardware-configuration.nix' >/dev/null";
      }
      {
        desc = "with a hardware config, it's used as is";
        succeed = "touch hosts/tmaster/hardware-configuration.nix && ! nixlab-install tmaster root@10.0.0.9 --dry-run | grep -c -- --generate-hardware-config >/dev/null";
      }
      {
        desc = "other options go to nixos-anywhere";
        succeed = "nixlab-install tmaster root@10.0.0.9 --dry-run -i /k --build-on remote | grep -cE -- '-i /k --build-on remote' >/dev/null";
      }
    ];
  };
}
