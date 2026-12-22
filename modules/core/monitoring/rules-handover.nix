# The runtime switch (modules/apps/handover): natively, the takeover's and
# retire step's textfile metrics; on Kubernetes, the takeover Jobs' init
# container (nixlab-handover, in <app>-restore-*: before the app's
# workload) and the retire and retire.running Jobs (<app>-handover-*,
# <app>-running-handover-*), from kube-state-metrics. Each alert has a
# rule per side, told apart by its side label (the native metrics carry it
# too): one alert, one name and labels, defined once. Plain data, a group
# of nixlab's rules like rules-leftovers.nix's (rules.nix puts them
# together); promtool tests it (tests/promtool/handover-rules-test.nix).
{
  groups = [
    {
      # The runtime switch (modules/apps/handover): natively, the takeover's and
      # retire step's textfile metrics; on Kubernetes, the takeover Jobs'
      # init container (nixlab-handover, in <app>-restore-*: before the
      # app's workload) and the retire and retire.running Jobs
      # (<app>-handover-*, <app>-running-handover-*), from
      # kube-state-metrics. Each alert has a rule per side, told apart
      # by its side label (the native metrics carry it too): one alert, one
      # name and labels, defined once.
      name = "nixlab.handover";
      rules =
        let
          docs = "docs: Switching an app between Kubernetes and native";
        in
        [
          {
            # Natively: a takeover that can't find the app's data, and so
            # doesn't start it (it never starts empty while the data may be
            # elsewhere); reason says why (modules/apps/handover explain).
            alert = "NixlabHandoverWaiting";
            expr = "nixlab_handover_waiting == 1";
            "for" = "30m";
            labels = {
              severity = "warning";
              side = "native";
            };
            annotations = {
              summary = "{{ $labels.app }} on {{ $labels.instance }} has waited 30 minutes for its data, and doesn't start ({{ $labels.reason }})";
              description = "retire-pending: the other side hasn't handed it over (its retire Job: kubectl -n <namespace> get jobs -l nixlab.dev/handover=retire). marker-unreadable or backups-unreadable: S3 can't be read (reachable? the keys?). backups-without-marker: it has backups but nobody says where its data is: restore them (nixlab-restore), or start it empty with apps.{{ $labels.app }}.fresh = true. journalctl -u nixlab-handover-{{ $labels.app }} says more. ${docs}.";
              when = "Natively: an app's takeover has found no data to start from, for 30 minutes.";
            };
          }
          {
            # On Kubernetes: the same, in the app's takeover Job (its init
            # container waits on; the app's workload isn't deployed
            # meanwhile); its log says why.
            alert = "NixlabHandoverWaiting";
            expr = ''kube_pod_init_container_status_running{container="nixlab-handover"} == 1'';
            "for" = "30m";
            labels = {
              severity = "warning";
              side = "kubernetes";
            };
            annotations = {
              summary = "{{ $labels.namespace }}/{{ $labels.pod }} (an app's takeover) has waited 30 minutes for its data: the app doesn't start";
              description = "Why: kubectl -n {{ $labels.namespace }} logs {{ $labels.pod }} -c nixlab-handover (its native node's retire step not done: systemctl status nixlab-handover-retire-<app> there; S3 unreadable; backups but no marker). ${docs}.";
              when = "On Kubernetes: an app's takeover Job has waited for its data in its nixlab-handover init container, for 30 minutes.";
            };
          }
          {
            # Natively: a takeover or retire run that fails (S3 down, a
            # restore error); systemd tries again, less and less often.
            alert = "NixlabHandoverStuck";
            expr = "nixlab_handover_failed == 1";
            "for" = "15m";
            labels = {
              severity = "warning";
              side = "native";
            };
            annotations = {
              summary = "The handover {{ $labels.role }} of {{ $labels.app }} on {{ $labels.instance }} keeps failing";
              description = "It's tried again, less and less often, but fails: journalctl -u nixlab-handover-{{ $labels.app }} (the takeover: the app doesn't start meanwhile) or -u nixlab-handover-retire-{{ $labels.app }} (the retire step). ${docs}.";
              when = "Natively: a handover step (the takeover or the retire step) fails, for 15 minutes.";
            };
          }
          {
            alert = "NixlabHandoverStuck";
            expr = ''kube_job_status_failed{job_name=~".+-handover-[0-9a-f]{8}"} > 0'';
            labels = {
              severity = "warning";
              side = "kubernetes";
            };
            annotations = {
              summary = "The handover Job {{ $labels.namespace }}/{{ $labels.job_name }} failed (the retire step, or its retire.running hook)";
              description = "kubectl -n {{ $labels.namespace }} logs job/{{ $labels.job_name }}. ${docs}.";
              when = "On Kubernetes: an app's retire or retire.running Job failed.";
            };
          }
          {
            alert = "NixlabHandoverConflict";
            expr = "nixlab_handover_conflict == 1";
            labels = {
              severity = "critical";
              side = "native";
            };
            annotations = {
              summary = "{{ $labels.app }} doesn't start on {{ $labels.instance }}: data handed over from Kubernetes, but it has data of its own";
              description = "Nothing was overwritten. Keep this side's data: delete the other side's (or set apps.<name>.fresh); keep the other side's: empty its state here. ${docs}.";
              when = "Natively: a takeover finds data handed over from Kubernetes and data of its own.";
            };
          }
          {
            alert = "NixlabHandoverConflict";
            # (Its hooks' init containers too: nixlab-hook-<hook>.)
            expr = ''kube_pod_init_container_status_waiting_reason{container=~"nixlab-handover|nixlab-hook-.+",reason="CrashLoopBackOff"} == 1'';
            "for" = "5m";
            labels = {
              severity = "critical";
              side = "kubernetes";
            };
            annotations = {
              summary = "{{ $labels.namespace }}/{{ $labels.pod }} (an app's takeover) fails (a conflict, the restore, or its takeover.before hook): the app doesn't start";
              description = "kubectl -n {{ $labels.namespace }} logs {{ $labels.pod }} -c {{ $labels.container }} says which. Nothing was overwritten. ${docs}.";
              when = "On Kubernetes: an app's takeover Job's nixlab-handover init container (or a hook's, nixlab-hook-<hook>) is crash-looping, for 5 minutes.";
            };
          }
        ];
    }
  ];
}
