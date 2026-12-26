# Cloudflare DDNS: the public records kept at your public IP. A module of
# nixlab's top-level evaluation (modules/top-level.nix): its nixidy module,
# merged into nixlab.modules.nixidy.dns with the rest of DNS's.
{
  nixlab.modules.nixidy.dns =
    {
      lib,
      config,
      ...
    }:

    let
      # The lab, read from the top-level evaluation (this evaluation's own
      # nixlab.top option: modules/top-level.nix), not from module arguments
      # threaded in through extraSpecialArgs.
      inherit (config.nixlab.top) lab;
      vars = lab.settings._nixlab.derived;
      nixlab = lab.library;
      # Every record, in order: { name; proxied; zone; ip ? null } (ip pins it):
      # the VPN's endpoint (with the VPN on), the Signal and Telegram proxies',
      # the public apps' hosts (exposure = "public"; lan ones get no public
      # record: Pi-hole resolves them on the LAN), your own; the same on both
      # runtimes (core/gateway/ ddns).
      gateway = nixlab.core.gateway.for {
        derived = vars;
        nixidy = config;
        inherit (nixlab) net;
      };
      inherit (gateway.ddns) records;

      cronJobResource = {
        apiVersion = "batch/v1";
        kind = "CronJob";
        metadata = {
          name = "cloudflare-ddns";
          namespace = vars.namespaces.dns;
        };
        spec = {
          schedule = if nixlab.ddns.minutes vars.ddns.publicIp == 60 then "0 * * * *" else "*/5 * * * *";
          concurrencyPolicy = "Forbid";
          successfulJobsHistoryLimit = 1;
          failedJobsHistoryLimit = 1;
          # Kept 3 days after it finished (a failed run's logs, over a
          # weekend), then deleted, if the history limits above haven't already.
          jobTemplate.spec.ttlSecondsAfterFinished = 3 * 86400;
          # A run takes seconds (each call gives up after 30 s: lib/ddns.nix);
          # one still running after 4 minutes is stopped, before the next is
          # due (at most every 5 minutes: none skipped for it).
          jobTemplate.spec.activeDeadlineSeconds = 240;
          jobTemplate.spec.template.spec = {
            restartPolicy = "OnFailure";
            containers = [
              {
                name = "ddns";
                # Pinned to a digest so the image can't change without a commit.
                image = nixlab.images."curl-jq";
                command = [
                  "/bin/sh"
                  "-c"
                ];
                args = [
                  (nixlab.ddns.script {
                    inherit records;
                    inherit (vars.ddns) publicIp;
                    inherit (vars) domain;
                    writer = "cluster";
                    tokenFile = "/secrets/api-token";
                  })
                ];
                volumeMounts = [
                  {
                    name = "cf-token";
                    mountPath = "/secrets";
                    readOnly = true;
                  }
                ];
              }
            ];
            volumes = [
              {
                name = "cf-token";
                secret.secretName = "cloudflare-api-token";
              }
            ];
          };
        };
      };
    in
    {
      docs.services.ddns.summary = "Keeps Cloudflare's DNS records at your public IP, for public apps and the VPN's endpoint.";

      # Only with Cloudflare (and cloudflare.ddns.enable); otherwise keeping the
      # VPN endpoint reachable is up to you (static IP or your own DDNS name in
      # wireguard_server_endpoint).
      applications.cloudflare-ddns = lib.mkIf (vars.ddns.enable && vars.kube) {
        namespace = vars.namespaces.dns;
        syncWave = 3;
        yamls = map builtins.toJSON [ cronJobResource ];
      };
    };
}
