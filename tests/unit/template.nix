# The starter repo (template/): it renders, its nodes evaluate, its local VM builds.
{
  baseVars,
  mkFlake,
  pkgs,
  testLib,
  testSecrets,
}:

{
  # The starter repo (template/): its flake, made by mkFlake, renders as is;
  # and with nodes, users and secrets filled in, its nodes evaluate.
  template-render = (mkFlake { src = ../../template; }).checks.x86_64-linux.manifests;
  # nixlab routes reads the render mkFlake builds into it (not
  # NIXLAB_APPS_DATA, which the other routes tests set by hand).
  template-routes = testLib.mkSandboxTest {
    name = "template-routes";
    runtimeInputs = [ pkgs.jq ];
    setup = "mkdir repo && cd repo && touch flake.nix vars.nix && unset NIXLAB_APPS_DATA";
    steps = [
      {
        desc = "it lists the template's routes";
        succeed = ''
          ${(mkFlake { src = ../../template; }).apps.x86_64-linux.routes.program} > out
          grep -E '^HOST +REACH' out
          [ "$(wc -l < out)" -gt 1 ]
        '';
      }
    ];
  };
  template-node =
    (mkFlake {
      src = ../../template;
      vars = baseVars;
      secretsFile = testSecrets;
      allowUnencryptedSecrets = true;
      hardwareConfig = _: ../../template/hosts/example/hardware-configuration.nix;
    }).checks.x86_64-linux.node-tmaster;

  # nix run .#vm builds: the template's master as a local VM.
  local-vm =
    let
      inherit
        ((mkFlake {
          src = ../../template;
          vars = baseVars;
          secretsFile = testSecrets;
          allowUnencryptedSecrets = true;
          hardwareConfig = _: ../../template/hosts/example/hardware-configuration.nix;
        }).apps.x86_64-linux.vm
        )
        program
        ;
    in
    pkgs.runCommand "local-vm" { } ''
      grep -q 'run-tmaster-vm' ${program}
      grep -q 'NIXLAB_VM_AGE_DIR' ${program}
      touch $out
    '';

}
