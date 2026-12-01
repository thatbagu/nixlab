# The command line (nixlab and its commands) in the build sandbox: the CLI
# itself, the library's own tools, and the bigger tests that have their own
# files in tests/ (tools.nix, lifecycle.nix, start.nix). The commands by
# area: tools-status.nix, tools-machines.nix, tools-secrets.nix.
{
  expect,
  is,
  lib,
  mkNixlab,
  mkTools,
  pkgs,
  templateSecretsData,
  templateVars,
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
      pkgs.gnugrep
    ];
    setup = "mkdir repo && cd repo && touch flake.nix vars.nix";
    steps = [
      {
        desc = "nixlab help lists every command";
        succeed = "nixlab help > out && for c in init doctor install add-node netboot reinstall unlock wake upgrade status exec new-app add-wg-user secrets rekey render update; do grep -qE \"^  $c \" out || exit 1; done";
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
      pkgs.gnugrep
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
    ];
  };

  # The `nix run` helpers, for real, in the build sandbox (tests/tools.nix).
  tools = import ../tools.nix {
    inherit pkgs tools testLib;
    # The template's Secrets plus a database's (nixlab.database), whose
    # password `nixlab secrets set` guards.
    databaseTools = mkTools {
      vars = templateVars;
      secretsData = {
        inherit
          ((mkNixlab {
            vars = templateVars;
            secretsFile = ../../template/secrets.yaml.example;
            hardwareConfig = _: ../../template/hosts/example/hardware-configuration.nix;
            extraAppModules = [
              (
                { nixlab, ... }:
                nixlab.database {
                  name = "myapp-db";
                  namespace = "myapp";
                }
              )
            ];
          }).nixidyEnv.config.nixlab.secrets
          )
          declared
          values
          ;
      };
    };
    formatTools = lib.genAttrs [ "toml" "yaml" ] (
      format:
      mkTools {
        vars = templateVars;
        secretsData = templateSecretsData;
        paths.vars = "vars.${format}";
      }
    );
  };

  # nixlab start, with scripted answers and stand-in tools (tests/start.nix).
  start = import ../start.nix { inherit pkgs testLib; };

  # add-node, upgrade, status, doctor (tests/lifecycle.nix).
  tool-lifecycle = import ../lifecycle.nix { inherit pkgs testLib tools; };
}
