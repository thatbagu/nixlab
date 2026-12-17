# Apps running natively as NixOS services (modules/nixos/native/apps),
# next to Kubernetes too. Plain data, a group of nixlab's rules like
# rules-leftovers.nix's (rules.nix puts them together); promtool tests it
# (tests/promtool/monitoring-rules-test.nix).
{
  groups = [
    {
      name = "nixlab.native-apps";
      rules = [
        {
          # Written every minute by nodes running native apps (modules/nixos/native/apps).
          alert = "NixlabNativeAppDown";
          expr = "nixlab_native_app_up == 0";
          "for" = "5m";
          labels.severity = "critical";
          annotations = {
            summary = "Native app {{ $labels.app }} isn't running on {{ $labels.instance }} (systemctl status {{ $labels.unit }})";
            description = "Its systemd unit (in the summary) stopped or keeps failing. Why: systemctl status and journalctl -u for that unit on the node.";
            when = "A native app's service isn't running, for 5 minutes.";
          };
        }
      ];
    }
  ];
}
