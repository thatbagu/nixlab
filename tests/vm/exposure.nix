# NixOS VM test of exposure (who can reach an app), without Kubernetes (the
# lighter lab): two native apps behind Caddy on the master, one lan (the
# default) and one public, with lan.subnet narrowed so that a second machine
# ("outside", the internet as far as the lab knows) is outside it. Machines
# are numbered by name: outside .1, tmaster .2. Checks that:
# - from outside, the public app answers and the lan app is refused (403)
# - from the master (inside lan.subnet), both answer
{
  pkgs,
  mkTestLab,
  testLib,
}:

let
  inherit (pkgs) lib;
  whoamiImage = pkgs.dockerTools.pullImage (builtins.fromJSON (builtins.readFile ./images.json))
    .vm-native-app.whoami;
  whoami =
    nixlab: name: port: extra:
    nixlab.app (
      {
        inherit name port;
        image = import ./image-ref.nix "vm-native-app" "whoami";
        runtime = "native";
        node = "tmaster";
        env.WHOAMI_PORT_NUMBER = port;
      }
      // extra
    );
  lab = mkTestLab {
    secretsFile = ./secrets.yaml;
    overrides = {
      profile = "single";
      kubernetes.enable = false;
      # Certificates from Caddy's internal CA (the VMs are offline).
      cloudflare.enable = false;
      pihole.enable = false;
      # The LAN is the master's half of a /31 (.2 and .3): outside (.1) isn't
      # in it.
      lan.subnet = "192.168.1.2/31";
    };
    replace.nodes.tmaster = {
      hostname = "tmaster";
      master = true;
      disk = "/dev/vda";
      tags = [
        "homelab"
        "master"
      ];
      address = "192.168.1.2";
    };
    extraAppModules = [
      (
        { nixlab, ... }:
        {
          imports = [
            (whoami nixlab "private" 8080 { })
            (whoami nixlab "open" 8081 { exposure = "public"; })
          ];
        }
      )
    ];
  };
  domain = "yourdomain.example.com";
  # The HTTP status of an app, through the master's gateway.
  status =
    app:
    "curl -sk -o /dev/null -w '%{http_code}' --max-time 10 --resolve ${app}.${domain}:443:192.168.1.2 https://${app}.${domain}/";
  answers = app: "[ \"$(${status app})\" = 200 ]";
in
testLib.mkVmTest {
  name = "nixlab-exposure";
  nodeName = "tmaster";
  specialArgs = lab.specialArgsFor "tmaster";
  node = {
    imports = lab.modulesFor "tmaster";
    virtualisation = {
      memorySize = 2048;
      cores = 2;
      emptyDiskImages = [ 1024 ];
      fileSystems."/persist" = {
        device = "/dev/vdb";
        fsType = "ext4";
        autoFormat = true;
        neededForBoot = true;
      };
    };
    system.activationScripts = {
      vmTestAgeKey.text = ''
        install -D -m 0400 ${./age-key.txt} /persist/etc/sops-nix/keys.txt
      '';
      setupSecrets.deps = [ "vmTestAgeKey" ];
      setupSecretsForUsers.deps = [ "vmTestAgeKey" ];
    };
    virtualisation.oci-containers.containers = lib.genAttrs [ "private" "open" ] (_: {
      imageFile = whoamiImage;
    });
    environment.systemPackages = [ pkgs.curl ];
  };
  extraNodes.outside = {
    environment.systemPackages = [ pkgs.curl ];
  };

  subtests = [
    {
      name = "the apps come up behind Caddy";
      steps = [
        {
          waitForUnit = "multi-user.target";
          timeout = 600;
        }
        {
          waitForUnit = "podman-private.service";
          timeout = 300;
        }
        {
          waitForUnit = "podman-open.service";
          timeout = 300;
        }
        {
          waitForUnit = "caddy.service";
          timeout = 300;
        }
      ];
    }
    {
      name = "from the master (inside lan.subnet): both apps answer";
      steps = [
        {
          desc = "the lan app";
          waitUntil = answers "private";
          timeout = 180;
        }
        {
          desc = "the public app";
          waitUntil = answers "open";
          timeout = 60;
        }
      ];
    }
    {
      name = "from outside lan.subnet: the public app answers, the lan app refuses";
      steps = [
        {
          on = "outside";
          waitForUnit = "multi-user.target";
          timeout = 300;
        }
        {
          on = "outside";
          desc = "the public app answers";
          waitUntil = answers "open";
          timeout = 120;
        }
        {
          on = "outside";
          desc = "the lan app answers 403";
          succeed = "[ \"$(${status "private"})\" = 403 ]";
        }
        {
          on = "outside";
          desc = "and never reaches the app";
          fail = "curl -sk --max-time 10 --resolve private.${domain}:443:192.168.1.2 https://private.${domain}/ | grep -c '^Hostname:'";
        }
      ];
    }
  ];

  onFailure = [
    "systemctl status caddy podman-private podman-open --no-pager | tail -30; journalctl -u caddy --no-pager | tail -20; cat /etc/caddy/caddy_config 2>/dev/null | head -60"
    {
      on = "outside";
      cmd = "curl -skv --max-time 10 --resolve private.${domain}:443:192.168.1.2 https://private.${domain}/ 2>&1 | tail -15";
    }
  ];
}
