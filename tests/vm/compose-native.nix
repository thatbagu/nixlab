# NixOS VM test of composeApp with runtime = "native": the Compose file of
# compose-app.nix, natively under Podman on one machine (no Kubernetes).
# Checks that both services run, that one reaches the other by its Compose
# name (they share the app container's network), and that the volume they
# share is the same node directory, kept across reboots.
{
  pkgs,
  mkVmLab,
  testLib,
  vmNode,
  nativeSingle,
  soloMaster,
}:

let
  inherit ((import ./images.nix { inherit pkgs; }).vm-app-backups) alpine;
  lab = mkVmLab {
    overrides = nativeSingle;
    replace.nodes.tmaster = soloMaster "192.168.1.1";
    extraAppModules = [
      (
        { nixlab, ... }:
        nixlab.composeApp {
          name = "pair";
          file = ../compose/vm.yml;
          runtime = "native";
          node = "tmaster";
        }
      )
    ];
  };
in
testLib.mkVmTest {
  name = "nixlab-compose-native";
  nodeName = "tmaster";
  specialArgs = lab.specialArgsFor "tmaster";
  node = {
    imports = [ (vmNode lab "tmaster" { }) ];
    # Both services' image, offline.
    virtualisation.oci-containers.containers = {
      pair.imageFile = alpine;
      pair-writer.imageFile = alpine;
    };
  };

  subtests = [
    {
      name = "both services run and reach each other by name";
      steps = [
        {
          waitForUnit = "podman-pair.service";
          timeout = 300;
        }
        {
          waitForUnit = "podman-pair-writer.service";
          timeout = 300;
        }
        {
          desc = "writer reached web by its Compose name, and wrote to the shared volume";
          waitUntil = "podman exec pair-writer cat /out/hello | grep -x reached-web";
          timeout = 120;
        }
        {
          desc = "web sees it in the same volume";
          succeed = "podman exec pair cat /srv/hello | grep -x reached-web";
        }
      ];
    }
    {
      name = "the shared volume is a node directory, kept across reboots";
      steps = [
        { succeed = "grep -rx reached-web /var/lib/nixlab/pair/"; }
        { shutdown = true; }
        { start = true; }
        {
          waitForUnit = "podman-pair.service";
          timeout = 300;
        }
        { succeed = "grep -rx reached-web /var/lib/nixlab/pair/"; }
      ];
    }
  ];

  onFailure = [
    "systemctl status podman-pair podman-pair-writer --no-pager | tail -30; podman ps -a"
  ];
}
