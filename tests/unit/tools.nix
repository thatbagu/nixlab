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
  tool-library-root = testLib.markWholeTree (
    testLib.mkSandboxTest {
      name = "library-root";
      runtimeInputs = [
        (mkTools {
          vars = import ../../template/vars.nix;
          mode = "library";
        }).update
        pkgs.nixfmt
        pkgs.nix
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
        # A release that can't be downloaded (offline here) fails, nothing
        # written (there's no file to keep: the install is fetched by its
        # hash at evaluation, never committed).
        {
          desc = "update: a Gateway API release that can't be downloaded fails";
          succeed = "! nixlab-update _release-hash https://github.com/kubernetes-sigs/gateway-api/releases/download/v9.9.9/standard-install.yaml >/dev/null 2>&1";
        }
        # pins/default.nix as the update tool writes it: evaluated and written
        # back whole, sorted, one setting a line, in nixfmt's style (what the
        # pins-layout check compares); nixlab's own is already so.
        {
          desc = "update: pins/default.nix read and written back is unchanged";
          succeed = "cp pins/default.nix .. && nixlab-update _pins-json | nixlab-update _write-pins && cmp pins/default.nix ../default.nix";
        }
        {
          desc = "update: writes pins/default.nix sorted and formatted, a release's url as a function";
          succeed = lib.concatStringsSep " && " [
            "d=sha256:$(printf '%064d' 1)"
            "printf '{\"releases\":{\"r\":{\"version\":\"1.0\",\"url\":\"https://e/v@version@/f.yaml\",\"tags\":\"https://e\"}},\"images\":{\"z\":\"quay.io/z/z:1@%s\",\"a\":{\"ref\":\"docker.io/a/a:2\",\"from\":\"test\"}}}' $d | nixlab-update _write-pins"
            "nixfmt --check pins/default.nix"
            "[ \"$(grep -oE '^  [a-z]+ =' pins/default.nix | tr -d ' \\n')\" = images=releases= ]"
            "[ \"$(grep -oE '^    [a-z]+ =' pins/default.nix | tr -d ' \\n')\" = a=z=r= ]"
            "grep -qF 'url = v: \"https://e/v\${v}/f.yaml\";' pins/default.nix"
            "[ \"$(nix eval --raw -f pins/default.nix --apply 'p: p.releases.r.url \"2.0\"')\" = https://e/v2.0/f.yaml ]"
            "[ \"$(nixlab-update _image-name quay.io/prometheus/node-exporter:v1.13.1@$d)\" = prometheus-node-exporter ]"
            "[ \"$(nixlab-update _image-name docker.io/library/redis:8)\" = redis ]"
          ];
        }
      ];
    }
  );
}
