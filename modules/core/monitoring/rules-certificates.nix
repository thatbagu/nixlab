# cert-manager's certificates: the gateway's HTTPS. Plain data, a group of
# nixlab's rules like rules-leftovers.nix's (rules.nix puts them
# together); promtool tests it (tests/promtool/monitoring-rules-test.nix).
{
  groups = [
    {
      name = "nixlab.certificates";
      rules = [
        {
          # cert-manager renews 30 days ahead, so this only fires when renewal
          # keeps failing.
          alert = "CertificateExpiringSoon";
          expr = "certmanager_certificate_expiration_timestamp_seconds - time() < 14 * 86400";
          for = "1h";
          labels.severity = "warning";
          annotations = {
            summary = "Certificate {{ $labels.namespace }}/{{ $labels.name }} expires in {{ $value | humanizeDuration }}";
            description = "cert-manager renews 30 days ahead, so renewing it keeps failing. Why: kubectl -n <namespace> describe certificate <name>, then its CertificateRequest (and, from Let's Encrypt, its Order and Challenge).";
            when = "A certificate expires in under 14 days, for an hour.";
          };
        }
        {
          alert = "CertificateNotReady";
          expr = ''certmanager_certificate_ready_status{condition="False"} == 1'';
          for = "1h";
          labels.severity = "warning";
          annotations = {
            summary = "Certificate {{ $labels.namespace }}/{{ $labels.name }} isn't ready";
            description = "It isn't issued (or renewed), so its hosts serve an old certificate or none. Why: kubectl -n <namespace> describe certificate <name>, then its CertificateRequest (and, from Let's Encrypt, its Order and Challenge).";
            when = "A certificate isn't Ready, for an hour.";
          };
        }
      ];
    }
  ];
}
