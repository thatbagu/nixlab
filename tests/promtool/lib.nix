# What the promtool unit tests here share. `values` use promtool's
# expanding notation: "0+60x30" = 0, 60, 120, ... (31 samples, one per
# interval).
{
  # input_series from { "<series>" = "<values>"; } (promtool loads them all
  # before evaluating: their order doesn't matter).
  series = s: builtins.attrValues (builtins.mapAttrs (series: values: { inherit series values; }) s);
  # A rule test expecting one alert, with these labels and annotations.
  fires = eval_time: alertname: exp_labels: exp_annotations: {
    inherit eval_time alertname;
    exp_alerts = [ { inherit exp_labels exp_annotations; } ];
  };

  # A check running promtool's unit tests: suites is a list of { rules;
  # tests; } (a rule file and its tests, as Nix data), each run in its own
  # directory (tests read rules.yaml); check: `promtool check rules` each
  # rule file first, failing on duplicate rules.
  check =
    pkgs: name:
    {
      suites,
      check ? false,
    }:
    pkgs.runCommand name { nativeBuildInputs = [ pkgs.prometheus.cli ]; } (
      pkgs.lib.concatImapStrings (i: s: ''
        mkdir ${toString i}
        cp ${pkgs.writeText "rules.yaml" (builtins.toJSON s.rules)} ${toString i}/rules.yaml
        cp ${pkgs.writeText "tests.yaml" (builtins.toJSON s.tests)} ${toString i}/tests.yaml
        ${pkgs.lib.optionalString check "promtool check rules --lint=duplicate-rules --lint-fatal ${toString i}/rules.yaml"}
        (cd ${toString i} && promtool test rules tests.yaml)
      '') suites
      + "touch $out\n"
    );
}
