# The starter repo (template/): it renders, its nodes evaluate, its local VM builds.
{
  baseVars,
  mkFlake,
  pkgs,
  testSecrets,
}:

{
  # The starter repo (template/): its flake, made by mkFlake, renders as is;
  # and with nodes, users and secrets filled in, its nodes evaluate.
  template-render = (mkFlake { src = ../../template; }).checks.x86_64-linux.manifests;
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
