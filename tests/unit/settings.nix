# The settings file in other formats (vars.toml, vars.yaml), and several of them.
{
  baseVarsJson,
  pkgs,
  testLib,
  varsFormatTest,
}:

{
  # vars.toml or vars.yaml instead of vars.nix: the same settings, the same
  # result (lib/build/vars-file.nix).
  vars-toml = varsFormatTest "toml" "json2toml ${baseVarsJson} $out/vars.toml";
  vars-yaml = varsFormatTest "yaml" "yq -p json -o yaml ${baseVarsJson} > $out/vars.yaml";
  # Several settings files: refused, naming them.
  vars-several = testLib.mkSandboxTest {
    name = "vars-several";
    runtimeInputs = [ pkgs.nix ];
    setup = "mkdir repo && cd repo && echo '{ }' > vars.nix && echo 'domain: x' > vars.yaml";
    steps = [
      {
        desc = "vars.nix and vars.yaml together are refused, naming both";
        succeed = "! nix-instantiate --eval -E '(import ${../../lib/build/vars-file.nix} { pkgs = null; }).find ./.' 2>err && grep -c 'your repo has vars.nix and vars.yaml: keep one of them' err >/dev/null";
      }
      {
        desc = "one of them is fine";
        succeed = "rm vars.nix && [ \"$(nix-instantiate --eval -E '(import ${../../lib/build/vars-file.nix} { pkgs = null; }).find ./.')\" = '\"vars.yaml\"' ]";
      }
    ];
  };

}
