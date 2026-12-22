# tools/nixlab.sh start: the quick start's boot-method choice, run for real
# (the sandboxed script itself, not the wizard it hands off to). No USB
# stick must never die; "it already runs Linux, with SSH" must never
# download the installer; new's hint under start must say just "Created",
# not what to run next (start already runs it). lsblk and curl are stood
# in (as tools-commit.nix's fakeNix stands in nix), so none of this needs
# the network or a real disk.
# Each step clears its own $HOME/*.log first and uses its own fresh
# directory: a sandbox test's steps share $HOME and the working directory
# (only `cd` inside a step's own subshell doesn't leak), so a later step
# would otherwise see an earlier one's logs and files.
{
  pkgs,
  testLib,
}:

let
  inherit (pkgs) lib;
  # An installer "image": content and its checksum agree, so fetch()'s own
  # check passes without a real download.
  isoContent = "fake-installer-bytes";
  isoSha256 = builtins.hashString "sha256" isoContent;
  # curl, as nixlab.sh calls it: `curl -fsSL <url.sha256>` (prints the sum)
  # and `curl -fL --progress-bar -o <file> <url>` (the download itself).
  # Every call is logged, so a test can check it was never made.
  fakeCurl = pkgs.writeShellScriptBin "curl" ''
    echo "$*" >> "$HOME/curl.log"
    out="" url=""
    while [ $# -gt 0 ]; do
      case "$1" in
        -o) out=$2; shift 2 ;;
        -*) shift ;;
        *) url=$1; shift ;;
      esac
    done
    case "$url" in
      *.sha256) printf '%s  -\n' ${lib.escapeShellArg isoSha256} ;;
      *) [ -n "$out" ] && printf '%s' ${lib.escapeShellArg isoContent} > "$out" ;;
    esac
  '';
  # lsblk, as usb_disks calls it on Linux: no USB disks at all (a runner,
  # or a machine with none plugged in).
  fakeLsblk = pkgs.writeShellScriptBin "lsblk" "exit 0";
  # Nix for nixlab.sh: records what it's asked to run (tools-commit.nix's
  # fakeNix), so "the wizard is reached" means `nix run <flake>#start` was.
  fakeNix = pkgs.writeShellScriptBin "nix" ''
    echo "$*" >> "$HOME/nix.log"
    case " $* " in *" --version "*) echo "nix (fake) 2.0" ;; esac
  '';
  env = "NIXLAB_TEMPLATE_DIR=${../../template} NIXLAB_GITHUB=no";
in
{
  quickstart = testLib.mkSandboxTest {
    name = "quickstart";
    runtimeInputs = [
      fakeCurl
      fakeLsblk
      fakeNix
      pkgs.git
    ];
    steps = [
      {
        desc = "new, standalone: says what to run next";
        succeed = ''
          rm -f "$HOME"/*.log
          d=$(mktemp -d) && cd "$d"
          ${env} sh ${../../tools/nixlab.sh} new mylab > out 2>&1
          cat out
          grep -q 'created mylab: next, cd mylab and run: sh .* init' out
        '';
      }
      {
        desc = lib.concatStringsSep "; " [
          "start, no USB stick: it waits, gives up, and reaches the wizard instead of dying"
          "and new, under start, says just \"Created\" (start continues by itself, so no \"run init\" hint)"
        ];
        succeed = ''
          rm -f "$HOME"/*.log
          d=$(mktemp -d) && cd "$d"
          ${env} sh ${../../tools/nixlab.sh} start > out 2>&1
          cat out
          # (One chain, not separate lines: set -e lets a standalone "! cmd"
          # line through either way, so the "no hint" check must stay part
          # of the same && chain as the others to actually fail the step.)
          grep -q 'No USB stick turned up' out \
            && grep -q 'cached at' out \
            && grep -q 'Created mylab\.' out \
            && ! grep -q 'next, cd' out \
            && grep -qE ' run \.#start( |$)' "$HOME/nix.log"
        '';
      }
      {
        desc = "start, choice 3 (it already runs Linux, with SSH): no installer is downloaded, and the wizard still runs";
        succeed = ''
          rm -f "$HOME"/*.log
          d=$(mktemp -d) && cd "$d"
          ${env} NIXLAB_BOOT_CHOICE=3 sh ${../../tools/nixlab.sh} start > out 2>&1
          cat out
          grep -qE ' run \.#start( |$)' "$HOME/nix.log"
          [ ! -s "$HOME/curl.log" ]
        '';
      }
    ];
  };
}
