# The starter repo (template/): it renders, its nodes evaluate, its local VM builds.
{
  baseVars,
  lib,
  mkFlake,
  pkgs,
  testLib,
  testSecrets,
  tools,
}:

{
  # The template carries AGENTS.md (+ CLAUDE.md pointing to it: §0g), so
  # `nixlab start` / `nix flake init -t` / `sh nixlab.sh new` write them into
  # every new lab repo. Every `nixlab <command>` it names must be a real
  # command (tools/default.nix cliCommands), so it can't rot.
  template-agents-md =
    let
      commandNames = pkgs.writeText "nixlab-command-names" (
        lib.concatMapStringsSep "\n" (c: c.name) tools.nixlab.commands
      );
    in
    pkgs.runCommand "template-agents-md" { } ''
      test -f ${../../template/AGENTS.md}
      test -f ${../../template/CLAUDE.md}
      grep -q 'AGENTS.md' ${../../template/CLAUDE.md}

      grep -oE '`nixlab [a-z][a-z-]*' ${../../template/AGENTS.md} \
        | sed 's/^`//' | awk '{print $2}' | sort -u > mentioned
      sort -u ${commandNames} > known
      unknown=$(comm -23 mentioned known)
      if [ -n "$unknown" ]; then
        echo "AGENTS.md names commands that don't exist (tools/default.nix cliCommands):"
        echo "$unknown"
        exit 1
      fi
      touch $out
    '';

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
