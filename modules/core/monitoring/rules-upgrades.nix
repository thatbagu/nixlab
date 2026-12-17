# Every node's nightly upgrade (modules/nixos/base/auto-upgrade), its
# gated rollout, and the catalog images the nodes build at their switch.
# Plain data, a group of nixlab's rules like rules-leftovers.nix's
# (rules.nix puts them together); promtool tests it
# (tests/promtool/monitoring-rules-test.nix).
{
  groups = [
    {
      name = "nixlab.upgrades";
      rules = [
        {
          # Written by each node's nixos-upgrade (modules/nixos/base/auto-upgrade).
          alert = "NixlabUpgradeFailed";
          expr = "nixlab_upgrade_success == 0";
          labels.severity = "warning";
          annotations = {
            summary = "The nightly upgrade failed on {{ $labels.instance }} (journalctl -u nixos-upgrade)";
            description = "The node keeps running its current system. Why: journalctl -u nixos-upgrade on it (with continuous deploys, a commit that doesn't build counts too: journalctl -u comin). Fix main and the next run picks it up, or run nix run .#upgrade (docs/updates.md).";
            when = "A node's last upgrade failed.";
          };
        }
        {
          alert = "NixlabUpgradeNotRunning";
          # (Continuous deploys run only on a new commit: a quiet week isn't a
          # stalled upgrade. Their failures still raise NixlabUpgradeFailed.)
          expr = "time() - nixlab_upgrade_last_run_timestamp_seconds{mode!=\"continuous\"} > 3 * 86400";
          labels.severity = "warning";
          annotations = {
            summary = "{{ $labels.instance }} hasn't run its nightly upgrade for 3 days";
            description = "Its upgrade timer isn't firing, or the node was off: systemctl list-timers nixos-upgrade on it.";
            when = "A node hasn't run its nightly upgrade for 3 days (not with continuous deploys).";
          };
        }
        {
          # The rollout stopped at this node: a node before it failed its
          # upgrade (that one raises NixlabUpgradeFailed), so it didn't
          # upgrade (modules/nixos/base/auto-upgrade/gate.nix).
          alert = "NixlabUpgradeHeld";
          expr = "nixlab_upgrade_held == 1";
          labels.severity = "warning";
          annotations = {
            summary = "The nightly upgrade is held on {{ $labels.instance }}: a node before it failed its upgrade";
            description = "Later nodes don't upgrade until it succeeds. Fix the failing node (NixlabUpgradeFailed, journalctl -u nixos-upgrade), or upgrade anyway: nixlab upgrade --force.";
            when = "A node's nightly upgrade is held because a node before it failed its upgrade.";
          };
        }
        {
          # Runs that didn't upgrade: held, the nodes before it not done
          # in time, or a reboot its drain couldn't make room for.
          alert = "NixlabUpgradeSkipped";
          expr = "nixlab_upgrade_skipped_runs >= 3";
          labels.severity = "warning";
          annotations = {
            summary = "{{ $labels.instance }} has skipped its nightly upgrade {{ $value }} times in a row";
            description = "It waited too long for the nodes before it (not Ready, still upgrading), or its pods couldn't leave before a reboot. journalctl -u nixos-upgrade says which.";
            when = "A node skipped its nightly upgrade 3 or more times in a row.";
          };
        }
        {
          # The image switch (autoUpgrade.imageSwitch, gate.nix
          # imageUpgrade) failed 3 times in a row for an image a pod on the
          # node waits for; it goes on trying, every hour at most.
          alert = "NixlabImageSwitchFailing";
          expr = "nixlab_image_upgrade_failures >= 3";
          labels.severity = "warning";
          annotations = {
            summary = "{{ $labels.instance }} failed {{ $value }} times in a row to switch for the catalog image {{ $labels.image }}";
            description = "A pod on it waits for that image, which the node builds when it switches to main, and its switch fails (journalctl -u nixos-upgrade -u nixlab-image-upgrade). It tries again every hour; fix main (or the node) and it picks it up, or run nix run .#upgrade.";
            when = "A node's switch for a missing catalog image failed 3 or more times in a row.";
          };
        }
        {
          # A catalog app's NixOS image is built by the nodes, at their
          # switch, and never pulled: the render may deploy it first.
          alert = "NixlabCatalogImageMissing";
          expr = ''max_over_time(kube_pod_container_status_waiting_reason{reason="ErrImageNeverPull"}[5m]) >= 1'';
          for = "15m";
          labels.severity = "warning";
          annotations = {
            summary = "{{ $labels.namespace }}/{{ $labels.pod }}: its catalog image isn't on its node yet: run nix run .#upgrade (or wait for the nightly upgrade)";
            description = "Its catalog app's NixOS image is built by the nodes when they switch, never pulled, and the node switches by itself within minutes (autoUpgrade.imageSwitch): that switch failed, or is off. Why: journalctl -u nixlab-image-upgrade -u nixos-upgrade on the node (NixlabImageSwitchFailing comes with it); then nix run .#upgrade.";
            when = "A pod waits in ErrImageNeverPull, for 15 minutes.";
          };
        }
      ];
    }
  ];
}
