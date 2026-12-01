{
  lib,
  config,
  vars,
  nixlab,
  ...
}:

let
  # Every record, in order: { name; proxied; zone; ip ? null } (ip pins it).
  own =
    map
      (name: {
        inherit name;
        proxied = false;
        zone = vars.domain;
      })
      (
        # The VPN's endpoint, with the VPN on.
        lib.optional vars.layers.vpn "vpn.${vars.domain}"
        ++ lib.optional vars.features.signalProxy "signal.${vars.domain}"
        ++ lib.optional vars.features.telegramProxy "telegram.${vars.domain}"
      );
  # Public apps (exposure = "public"): their hosts at the public IP. Lan
  # ones get no public record (Pi-hole resolves them on the LAN).
  publicApps = map vars.ddns.recordFor (
    lib.unique (
      lib.sort lib.lessThan (
        lib.concatMap (e: e.hosts) (
          lib.filter (e: e.exposure == "public") (lib.attrValues config.nixlab.gateway.exposures)
        )
      )
    )
  );
  records = vars.ddns.merge (own ++ publicApps);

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
      jobTemplate.spec.template.spec = {
        restartPolicy = "OnFailure";
        containers = [
          {
            name = "ddns";
            # Pinned to a digest so the image can't change without a commit.
            image = "docker.io/badouralix/curl-jq:latest@sha256:7f3c18b2a7d72e8f6f89d5395f171d37a83d6015b6de718e5f4c5396305981b7";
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
  # Only with Cloudflare (and cloudflare.ddns.enable); otherwise keeping the
  # VPN endpoint reachable is up to you (static IP or your own DDNS name in
  # wireguard_server_endpoint).
  applications.cloudflare-ddns = lib.mkIf (vars.ddns.enable && vars.kube) {
    namespace = vars.namespaces.dns;
    syncWave = 3;
    yamls = map builtins.toJSON [ cronJobResource ];
  };
}
