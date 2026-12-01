# nixlab start (tools/start.nix), run in the build sandbox against a copy of
# the template, with every answer scripted (NIXLAB_*) and the tools it drives
# replaced by stand-ins that record how they're called: it writes the
# settings, runs init with the lab's shape, proposes the disk the hardware
# readout suggests, installs through add-node with the right arguments,
# commits, and never erases a machine without the typed confirmation.
# (Pairing itself is vm-pairing; GitHub is never touched: NIXLAB_GITHUB=no.)
{ pkgs, testLib }:

let
  inherit (pkgs) lib;
  stub = name: text: pkgs.writeShellScriptBin "nixlab-${name}" text;
  tools = {
    # As the real init does with --format toml: vars.nix moves to vars.toml.
    init = stub "init" ''
      echo "shape=$NIXLAB_SHAPE format=$NIXLAB_FORMAT changed=''${NIXLAB_SETTINGS_CHANGED:-}" >> "$HOME/calls"
      if [ "$NIXLAB_FORMAT" = toml ]; then mv vars.nix vars.toml; fi
    '';
    secrets = stub "secrets" ''cat > /dev/null; echo "secrets $*" >> "$HOME/calls"'';
    discover = stub "discover" "echo '[]'";
    pair = stub "pair" ''
      echo "pair $*" >> "$HOME/calls"
      echo '{"arch":"x86_64","cpus":4,"memory":17179869184,"tpm":true,"mac":"aa:bb:cc:dd:ee:ff","disks":[{"name":"nvme0n1","size":1000204886016,"type":"disk","tran":"nvme","model":"WD"},{"name":"sdb","size":32017047552,"type":"disk","tran":"usb","model":"SanDisk"}],"proposedDisk":"/dev/nvme0n1"}'
    '';
    addNode = stub "add-node" ''
      echo "add-node $*" >> "$HOME/calls"
      mkdir -p "hosts/$1" && echo '{ }' > "hosts/$1/hardware-configuration.nix"
    '';
  };
  start = import ../tools/start.nix {
    inherit pkgs tools;
    varsPath = "vars.nix";
    mkTool = a: pkgs.writeShellApplication (a // { name = "nixlab-${a.name}"; });
  };
  answers = lib.concatStringsSep " " [
    "NIXLAB_GITHUB=no"
    "NIXLAB_USERNAME=egor"
    "NIXLAB_TIMEZONE=Asia/Almaty"
    "NIXLAB_SHAPE=simple"
    "NIXLAB_LAN_SUBNET=192.168.7.0/24"
    "NIXLAB_LAN_GATEWAY=192.168.7.1"
    "NIXLAB_LAN_OK=y"
    "NIXLAB_CLOUDFLARE=n"
    "NIXLAB_DOMAIN=home.arpa"
    "NIXLAB_REPO=someone/lab"
    "NIXLAB_MACHINE=192.168.7.20"
    "NIXLAB_NODE_NAME=box"
  ];
in
testLib.mkSandboxTest {
  name = "start";
  runtimeInputs = [
    start
    pkgs.git
  ];
  setup = ''
    cp -r ${../template} repo && chmod -R u+w repo && cd repo
    git init -q && git add -A
  '';
  steps = [
    {
      desc = "without a typed confirmation, nothing is erased (no terminal: it stops)";
      fail = "${answers} nixlab-start </dev/null";
    }
    {
      desc = "...and add-node wasn't called";
      succeed = "! grep -q add-node $HOME/calls";
    }
    {
      desc = "with the confirmation given (NIXLAB_YES), it runs to the end";
      succeed = "${answers} NIXLAB_YES=1 NIXLAB_USB_WRITTEN=1 NIXLAB_FORMAT=toml nixlab-start </dev/null > out";
    }
    {
      desc = "the settings are written";
      succeed = lib.concatStringsSep " && " [
        "grep -q '^  username = \"egor\";' vars.toml"
        "grep -q '^  timezone = \"Asia/Almaty\";' vars.toml"
        "grep -q '^  domain = \"home.arpa\";' vars.toml"
        "grep -q '^  cloudflare.enable = false;' vars.toml"
        "grep -q '^  gitRepository = \"https://github.com/someone/lab.git\";' vars.toml"
        "grep -q '^  upstreamDns = \"192.168.7.1\";' vars.toml"
        "grep -q '^  lan.subnet = \"192.168.7.0/24\";' vars.toml"
      ];
    }
    {
      # (Told the settings changed: it syncs the cluster's Secrets for the
      # new ones, not the template's its build knows.)
      desc = "init ran with the lab's shape and the settings' format, told they changed";
      succeed = "grep -qx 'shape=simple format=toml changed=1' $HOME/calls";
    }
    {
      desc = "it paired with the machine";
      succeed = "grep -q '^pair 192.168.7.20 --json$' $HOME/calls";
    }
    {
      desc = "add-node installs on the proposed disk (the internal NVMe, not the stick)";
      succeed = "grep -qx 'add-node box root@192.168.7.20 --master --disk /dev/nvme0n1 --address 192.168.7.20 --yes' $HOME/calls";
    }
    {
      desc = "it committed the lab and the machine's hardware config";
      succeed = "git log --format=%s | grep -qx 'nixlab start' && git log --format=%s | grep -qx 'hosts: box'";
    }
    {
      desc = "it says to boot from the stick nixlab.sh just wrote";
      succeed = "grep -q 'Boot it from the USB stick you just wrote' out";
    }
    {
      desc = "it ends with the router settings: the reservation for the machine's network card";
      succeed = "grep -q 'reserve 192.168.7.20 for aa:bb:cc:dd:ee:ff' out";
    }
    {
      desc = "after init moved vars.nix away, it still finished: your user from memory, not the file";
      succeed = "test ! -e vars.nix && grep -q 'Log in: ssh -i ~/.ssh/nixlab-cluster egor@192.168.7.20' out";
    }
    {
      desc = "a lab whose settings aren't the template's vars.nix is refused (it sets up new labs)";
      succeed = "if out2=$(${answers} nixlab-start </dev/null 2>&1); then exit 1; fi; grep -c 'sets up new labs' <<<\"$out2\" >/dev/null";
    }
    {
      desc = "GitHub isn't touched";
      succeed = "grep -q 'Not putting it on GitHub' out";
    }
  ];
}
