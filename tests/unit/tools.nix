# The command line (nixlab and its commands) in the build sandbox: the CLI
# itself and the library's own tools. The commands by area:
# tools-status.nix, tools-machines.nix; the bigger tests have their own files
# in tests/unit/ (tools-sandbox.nix, lifecycle.nix, start.nix, install.nix,
# unlock.nix, reinstall.nix, rekey.nix, split-key.nix).
{
  expect,
  is,
  lib,
  mkTools,
  pkgs,
  testLib,
  tools,
}:

{
  # nixlab <command> runs nixlab-<command>; help lists them; old names stay.
  cli = testLib.mkSandboxTest {
    name = "cli";
    runtimeInputs = [
      tools.nixlab
      tools.wake
    ];
    setup = "mkdir repo && cd repo && touch flake.nix vars.nix";
    steps = [
      {
        desc = "nixlab help lists every command";
        succeed = "nixlab help > out && for c in start doctor install add-node replace-node remove-node promote netboot reinstall unlock wake upgrade status logs new-app add-wg-user secrets rekey render update; do grep -qE \"^  $c \" out || exit 1; done";
      }
      {
        desc = "init and routes are hidden from the list, and still commands (with their --help)";
        succeed = "! grep -qE '^  (init|routes) ' out && nixlab init --help | grep -c '^Usage: nixlab init' >/dev/null && nixlab routes --help | grep -c 'nixlab status --offline' >/dev/null";
      }
      {
        desc = "no command: the list";
        succeed = "nixlab | grep -c 'nixlab <command>' >/dev/null";
      }
      {
        desc = "a command's --help: its usage";
        succeed = "nixlab rekey --help | grep -c '^Usage: nixlab rekey' >/dev/null";
      }
      {
        desc = "an unknown command is refused";
        succeed = "! nixlab nosuch 2>err && grep -c 'no command' err >/dev/null";
      }
      {
        desc = "nixlab wake runs nixlab-wake (same exit code)";
        succeed = "set +e; nixlab wake >/dev/null 2>&1; a=$?; nixlab-wake >/dev/null 2>&1; b=$?; [ $a = 2 ] && [ $a = $b ]";
      }
    ];
  };

  # Every tool is a command of the nixlab CLI.
  tools-cli = expect "tools-cli" [
    (is (
      builtins.attrNames (removeAttrs tools ([ "nixlab" ] ++ map (c: c.name) tools.nixlab.commands))
      == [ ]
    ) "every tool is a nixlab command (tools/default.nix cliCommands)")
  ];

  # nixlab's own tools (library = true: update, ...) accept nixlab's own
  # tree as the repository's root (Renovate's fixup runs `nix run
  # .#update`; after system/ moved, they refused it).
  tool-library-root = testLib.mkSandboxTest {
    name = "library-root";
    runtimeInputs = [
      (mkTools {
        vars = import ../../template/vars.nix;
        mode = "library";
      }).update
      pkgs.nixfmt
    ];
    # It reads the charts with nix eval (offline here: it finds no updates).
    setup = ''
      cp -r ${lib.cleanSource ../../.} repo && chmod -R u+w repo && cd repo
      export NIX_CONFIG='experimental-features = nix-command'
    '';
    steps = [
      {
        desc = "update runs in nixlab's repository";
        succeed = "out=$(nixlab-update list 2>err); [[ $out == '['*']' ]]; [ \"$(grep -c 'Run this from the root' err)\" = 0 ]";
      }
      # A Gateway API release that can't be downloaded (offline here) leaves
      # its pin and CRDs as they were.
      {
        desc = "update: a Gateway API release that can't be downloaded keeps its pin";
        succeed = "cp pins/gateway-api.nix pins/gateway-api-crds.yaml .. && ! nixlab-update _pin-gateway-api 9.9.9 2>/dev/null && cmp pins/gateway-api.nix ../gateway-api.nix && cmp pins/gateway-api-crds.yaml ../gateway-api-crds.yaml";
      }
      # pins/chart-images.nix as the update tool writes it: sorted, in nix
      # fmt's style, each image with its digest.
      {
        desc = "update: writes pins/chart-images.nix sorted and formatted";
        succeed = "d=sha256:$(printf '%064d' 1); printf 'quay.io/b/c:v1 %s\\nlonghornio/a:v2 %s\\n' $d $d | nixlab-update _write-chart-images && nixfmt --check pins/chart-images.nix && [ \"$(grep -oE '\"[^\"]+\" = \"[^\"]+\"' pins/chart-images.nix | tr '\\n' ,)\" = \"\\\"longhornio/a:v2\\\" = \\\"$d\\\",\\\"quay.io/b/c:v1\\\" = \\\"$d\\\",\" ]";
      }
    ];
  };
}
