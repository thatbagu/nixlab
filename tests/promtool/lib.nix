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
  # rule file first, failing on duplicate rules. promtool compares an
  # alert's annotations whole: a test lists those that depend on its series
  # (with a template); the constant ones (every `when`, descriptions
  # without a template: docs/alerts.md's text) are filled in from the rule
  # (by its alert and labels).
  check =
    pkgs: name:
    {
      suites,
      check ? false,
    }:
    let
      inherit (pkgs) lib;
      withConstants =
        rules: tests:
        let
          all = lib.concatMap (g: g.rules) rules.groups;
          constants =
            alertname: labels:
            let
              rule = lib.findFirst (
                r:
                (r.alert or null) == alertname
                && lib.all (k: (labels.${k} or null) == r.labels.${k}) (lib.attrNames (r.labels or { }))
              ) null all;
            in
            if rule == null then
              { }
            else
              lib.filterAttrs (_: v: !(lib.hasInfix "{{" v)) (rule.annotations or { });
          fill =
            a:
            a
            // lib.optionalAttrs (a ? exp_alerts) {
              exp_alerts = map (
                e:
                e
                // {
                  exp_annotations = constants a.alertname (e.exp_labels or { }) // e.exp_annotations or { };
                }
              ) a.exp_alerts;
            };
        in
        tests
        // {
          tests = map (
            t: t // lib.optionalAttrs (t ? alert_rule_test) { alert_rule_test = map fill t.alert_rule_test; }
          ) tests.tests;
        };
    in
    pkgs.runCommand name { nativeBuildInputs = [ pkgs.prometheus.cli ]; } (
      pkgs.lib.concatImapStrings (i: s: ''
        mkdir ${toString i}
        cp ${pkgs.writeText "rules.yaml" (builtins.toJSON s.rules)} ${toString i}/rules.yaml
        cp ${pkgs.writeText "tests.yaml" (builtins.toJSON (withConstants s.rules s.tests))} ${toString i}/tests.yaml
        ${pkgs.lib.optionalString check "promtool check rules --lint=duplicate-rules --lint-fatal ${toString i}/rules.yaml"}
        (cd ${toString i} && promtool test rules tests.yaml)
      '') suites
      + "touch $out\n"
    );
}
