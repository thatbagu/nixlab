# The nodes' login shell may be fish, which doesn't parse bash: the tools'
# commands reach a node as a line for bash (remote_line, tools/default.nix),
# and the <check>-fish variants (testLib.withFishLogin) run a tool's test
# with fish as that login shell. This checks their stand-in itself: a bash
# command sent as it is fails there, as it does on a real node, and is
# recorded as not wrapped; the tools' wrapper reaches the node.
{ pkgs, testLib }:

let
  # Records the command it got, and runs it.
  node = pkgs.writeShellScript "node" ''
    printf '%s\n' "''${@: -1}" > "$HOME/got"
    exec ${pkgs.bash}/bin/bash -c "''${@: -1}"
  '';
in
{
  tool-fish-login = testLib.mkSandboxTest {
    name = "fish-login";
    setup = "export NIXLAB_FISH_NODE=${node}";
    steps = [
      {
        desc = "a bash if/then/fi sent as it is: fish refuses it, and it's recorded";
        succeed = ''
          if ${testLib.fishSsh} ci@node 'if true; then echo yes; fi' > out 2> err; then exit 1; fi
          grep -F 'Missing end' err
          grep -xF 'if true; then echo yes; fi' $HOME/fish-unwrapped
          [ ! -e $HOME/got ]
        '';
      }
      {
        desc = "the tools' wrapper: fish starts bash with it; the command, its output and exit status reach the node and back";
        succeed = ''
          rm $HOME/fish-unwrapped
          cmd='if [ -n "$HOME" ]; then echo "in bash $BASH_VERSION"; exit 7; fi'
          line="bash -c 'eval \"\$(printf %s $(printf %s "$cmd" | base64 -w0) | base64 -d)\"'"
          status=0; ${testLib.fishSsh} ci@node "$line" > out || status=$?
          [ "$status" = 7 ]
          grep -F 'in bash ' out
          [ "$(cat $HOME/got)" = "$cmd" ]
          [ ! -e $HOME/fish-unwrapped ]
          grep -c "^bash -c eval " $HOME/fish-ran
        '';
      }
    ];
  };
}
