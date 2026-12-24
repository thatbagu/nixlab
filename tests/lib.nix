# Tests written as Nix data. Each test is a list of steps; these functions
# turn them into what the runners execute (a NixOS VM test driver script, or a
# sandboxed build), so nobody has to write the Python or the shell by hand.
#
# A step is one of:
#   { succeed = "cmd"; }                       command must exit 0
#   { fail = "cmd"; }                          command must exit non-zero
#                                              (VM tests: no time limit, unless
#                                              the step gives a timeout)
#   { waitUntil = "cmd"; timeout = 300; }      retry until it exits 0
#   { waitForUnit = "k3s.service"; timeout = 300; }   (VM tests only)
#   { shutdown = true; on = "tmaster"; }        power a machine off (VM tests only)
#   { start = true; on = "tmaster"; }           boot it again (VM tests only)
#   { waitForShutdown = true; on = "tworker"; }
#                                              wait until it powers itself off
# In VM tests with several machines, `on = "client";` runs a step on another
# one (default: the main node).
# Commands run in bash; add `desc` to any step for a readable log line. A
# multi-line succeed or waitUntil step fails if any of its commands fails
# (set -e, in VM and sandbox tests alike; a `! cmd` line in the middle
# doesn't count, as set -e ignores it). In sandbox tests a failure inside
# $(...) counts too (the builder sets inherit_errexit).
# The VM test driver uses pipefail: never end a pipe in `grep -q` (it exits at
# the first match, the writer dies of SIGPIPE, and the match counts as a
# failure). Use `grep -c PATTERN >/dev/null`, which reads all its input.
{ pkgs }:

let
  inherit (pkgs) lib;

  py = builtins.toJSON; # a JSON string is a valid Python string literal

  # One step as Python statement lines (unindented).
  vmStep =
    mainNode: step:
    let
      t = toString (step.timeout or 300);
      node = step.on or mainNode;
      # succeed and fail have no time limit unless the step gives one.
      limit = lib.optionalString (step ? timeout) ", timeout=${toString step.timeout}";
      # The driver's own timeout runs the command in the background of the
      # console, where a program touching the terminal (nixos-anywhere, ssh)
      # stops and hangs until the limit; timeout --foreground keeps it in
      # front. The driver's set -euo pipefail doesn't reach the inner bash.
      bounded =
        cmd:
        if step ? timeout then
          "timeout --foreground ${toString step.timeout} bash -euo pipefail -c ${lib.escapeShellArg cmd}"
        else
          cmd;
    in
    lib.optional (step ? desc) "# ${step.desc}"
    ++ [
      (
        if step ? succeed then
          "${node}.succeed(${py (bounded step.succeed)})"
        else if step ? fail then
          "${node}.fail(${py step.fail}${limit})"
        else if step ? waitUntil then
          "${node}.wait_until_succeeds(${py step.waitUntil}, timeout=${t})"
        else if step ? waitForUnit then
          "${node}.wait_for_unit(${py step.waitForUnit}, timeout=${t})"
        else if step ? shutdown then
          "${node}.shutdown()"
        else if step ? start then
          "${node}.start()"
        else if step ? waitForShutdown then
          "${node}.wait_for_shutdown()"
        else
          throw "unknown test step: ${builtins.toJSON step}"
      )
    ];

  indent = n: map (l: lib.fixedWidthString n " " "" + l);
  lines = ls: lib.concatMapStrings (l: l + "\n") ls;

  shellStep =
    step:
    let
      desc = step.desc or (step.succeed or step.fail or step.waitUntil);
      t = toString (step.timeout or 60);
    in
    # A succeed or waitUntil step runs under set -e, so a failing command
    # anywhere in a multi-line step fails it, not only the last one (as the
    # VM test driver does). Not inside `if ( ... )`: bash ignores set -e in
    # a condition, subshells included. A fail step only needs to exit
    # non-zero, as before (its earlier lines may be setup).
    if step ? succeed then
      ''
        ( set -e
        ${step.succeed}
        )
        if [[ $? -eq 0 ]]; then pass ${lib.escapeShellArg desc}; else fail ${lib.escapeShellArg desc}; fi
      ''
    else if step ? fail then
      ''
        if ( ${step.fail} ); then fail ${lib.escapeShellArg desc}; else pass ${lib.escapeShellArg desc}; fi
      ''
    else if step ? waitUntil then
      ''
        ok=; for _ in $(seq 1 ${t}); do
          ( set -e
          ${step.waitUntil}
          )
          if [[ $? -eq 0 ]]; then ok=1; break; fi; sleep 1
        done
        if [[ -n "$ok" ]]; then pass ${lib.escapeShellArg desc}; else fail ${lib.escapeShellArg desc}; fi
      ''
    else
      throw "step not supported outside VM tests: ${builtins.toJSON step}";

  sandboxTest =
    {
      name,
      runtimeInputs ? [ ],
      setup ? "",
      steps,
    }@args:
    pkgs.runCommand "test-${name}"
      {
        nativeBuildInputs = runtimeInputs;
        passthru.fishLogin = sandboxTest (fishLogin args);
      }
      ''
        set -uo pipefail
        export HOME=$TMPDIR/home; mkdir -p "$HOME"
        failures=0
        pass() { printf 'PASS %s\n' "$1"; }
        fail() { printf 'FAIL %s\n' "$1"; failures=$((failures + 1)); }
        ${setup}
        # The steps count failures themselves: one mustn't end the build (the
        # builder runs with set -e).
        set +e
        ${lib.concatMapStrings shellStep steps}
        if [[ $failures -gt 0 ]]; then echo "$failures step(s) failed"; exit 1; fi
        touch $out
      '';

  sshCommand = pkgs.writeShellScript "ssh-command" ''
    c=$1
    case $c in
      "bash -c 'eval \"\$(printf %s "*" | base64 -d)\"'")
        b=''${c#*printf %s }
        printf '%s' "''${b%% | base64 -d*}" | ${pkgs.coreutils}/bin/base64 -d
        ;;
      *) printf '%s' "$c" ;;
    esac
  '';

  # A sandbox test again, the nodes' login shell fish: ssh's line goes to
  # fish (fishSsh), which runs it as the node would. A line that isn't the
  # tools' bash wrapper is recorded ($HOME/fish-unwrapped) and fails the
  # test; the wrapper's bash (fishBash) hands the command it decodes to the
  # test's own stand-in ssh, which answers as before.
  fishLogin =
    args:
    args
    // {
      name = "${args.name}-fish";
      setup = ''
        ${args.setup or ""}
        export NIXLAB_FISH_NODE=$NIXLAB_SSH NIXLAB_SSH=${fishSsh}
      '';
      steps = args.steps ++ [
        {
          desc = "fish ran every command it got, each a line for bash";
          succeed = "if [ -e $HOME/fish-unwrapped ]; then cat $HOME/fish-unwrapped; exit 1; fi; [ -s $HOME/fish-ran ]";
        }
      ];
    };
  fishSsh = pkgs.writeShellScript "fish-ssh" ''
    line=''${*: -1}
    case $line in
      "bash -c 'eval \"\$(printf %s "*" | base64 -d)\"'") ;;
      *) printf '%s\n' "$line" >> "$HOME/fish-unwrapped" ;;
    esac
    NIXLAB_FISH_ARGS=$(printf '%q ' "''${@:1:$#-1}")
    export NIXLAB_FISH_ARGS NIXLAB_FISH_PATH=$PATH PATH=${fishBash}/bin:$PATH
    exec ${pkgs.fish}/bin/fish --no-config -c "$line"
  '';
  # The bash fish starts for the wrapper: the command, decoded by a real
  # bash from the wrapper's own words, goes to the test's stand-in ssh
  # ($NIXLAB_FISH_NODE, with ssh's arguments), stdin and exit status too.
  fishBash = pkgs.writeShellScriptBin "bash" ''
    export PATH=$NIXLAB_FISH_PATH
    echo "bash $*" >> "$HOME/fish-ran"
    if [[ $# != 2 || $1 != -c || $2 != 'eval "$(printf %s '*' | base64 -d)"' ]]; then
      printf 'bash %s\n' "$*" >> "$HOME/fish-unwrapped"
      exit 98
    fi
    script=$(${pkgs.bash}/bin/bash -c "printf %s ''${2#eval }")
    eval "args=($NIXLAB_FISH_ARGS)"
    exec $NIXLAB_FISH_NODE "''${args[@]}" "$script"
  '';
in
{
  # A NixOS VM test. subtests: [ { name; steps = [ ... ]; } ].
  # The node boots first; every subtest runs in order. onFailure: commands
  # whose output is printed when a step fails (logs, state), to see why; a
  # string runs on the main node, { on = "client"; cmd = "..."; } elsewhere.
  # extraNodes: more machines (e.g. a VPN client), { name = module; }.
  # startFirst: steps run before the other machines boot, on machines that
  # boot first (their `on`), e.g. an S3 target set up before the nodes that
  # use it at boot (tests/vm/s3.nix's ready).
  # testScript: the test in plain Python (the test driver's), instead of
  # subtests and onFailure.
  mkVmTest =
    {
      name,
      node,
      specialArgs ? { },
      nodeName ? "machine",
      extraNodes ? { },
      subtests ? [ ],
      onFailure ? [ ],
      startFirst ? [ ],
      testScript ? null,
    }:
    let
      # The machines startFirst's steps run on boot first, alone.
      firstNodes = lib.unique (map (st: st.on or nodeName) startFirst);
    in
    pkgs.testers.runNixOSTest {
      inherit name;
      node.specialArgs = specialArgs;
      # nixlab's node config sets nixpkgs options (allowUnfree).
      node.pkgsReadOnly = false;
      nodes = {
        ${nodeName} = node;
      }
      // extraNodes;
      testScript =
        if testScript != null then
          testScript
        else
          lines (
            map (n: "${n}.start()") firstNodes
            ++ lib.concatMap (vmStep nodeName) startFirst
            ++ [
              "start_all()"
              "try:"
            ]
            ++ indent 4 (
              lib.concatMap (
                st: [ "with subtest(${py st.name}):" ] ++ indent 4 (lib.concatMap (vmStep nodeName) st.steps)
              ) subtests
            )
            ++ [ "except Exception:" ]
            ++ indent 4 (
              lib.concatMap (
                f:
                let
                  node = if builtins.isString f then nodeName else f.on or nodeName;
                  cmd = if builtins.isString f then f else f.cmd;
                  # Only machines that are up: execute() would boot one that isn't.
                in
                [
                  "if ${node}.booted:"
                  "    print(${py "--- ${node}: ${cmd}"})"
                  "    print(${node}.execute(${py cmd})[1])"
                ]
              ) onFailure
              ++ [ "raise" ]
            )
          );
    };

  # A test that runs commands in the build sandbox (no network, a throwaway
  # $HOME). runtimeInputs: packages on PATH. setup: commands run first.
  # Its .fishLogin: the same test with fish as the nodes' login shell
  # (fishLogin, below; withFishLogin makes it a check).
  mkSandboxTest = sandboxTest;

  # Marks a check as reading the whole repository tree (`lib.cleanSource`
  # or a plain path of the repo root, e.g. tests/unit/repo.nix's
  # formatting, pins.nix's pins, scaffold.nix's scaffold): its drvPath
  # then changes on any file change anywhere in the repo, even a pure
  # move. `.github/workflows/drv-proof.yml`'s allowlist (which checks a
  # pure-move refactor may leave differing) is computed from this flag
  # by tools/ci/drv-proof.sh's `list`, read off the very same per-check
  # eval it already forces to get each check's drvPath (never a second
  # pass over every check), so a new whole-tree check needs only
  # `markWholeTree`, not a second, hand-typed list to keep in sync.
  markWholeTree = drv: drv // { wholeTree = true; };

  # Checks, and the fish variant (<name>-fish) of the named ones:
  # withFishLogin [ "tool-status" ] { tool-status = mkSandboxTest { ... }; }
  withFishLogin =
    names: checks:
    checks // lib.listToAttrs (map (n: lib.nameValuePair "${n}-fish" checks.${n}.fishLogin) names);

  # For a stand-in ssh: the command a tool sent it (its last argument), as
  # the tool wrote it. The tools send bash -c 'eval "$(printf %s <base64> |
  # base64 -d)"' (remote_line, tools/default.nix), which this decodes;
  # anything else comes back as it is. cmd=$(${sshCommand} "${@: -1}")
  inherit sshCommand;
  # A stand-in ssh whose node has fish as its login shell, really running
  # what it's sent (fishLogin). NIXLAB_FISH_NODE: the stand-in that answers.
  inherit fishSsh;

  # A check that passes when every assertion holds, and otherwise fails with
  # the messages of those that don't.
  expect =
    name: assertions:
    let
      failed = lib.filter (a: !a.ok) assertions;
    in
    if failed == [ ] then
      pkgs.runCommand "test-${name}" { } "touch $out"
    else
      throw "test ${name} failed:\n${lib.concatMapStringsSep "\n" (a: "  - ${a.msg}") failed}";
  is = ok: msg: { inherit ok msg; };
}
