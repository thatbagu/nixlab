# A native app's Secrets: sops-nix reads the same secrets/k8s/ files the
# cluster gets, for its env (secretEnv), its keys as files (secretFiles),
# and (a NixOS-module app) env/secretEnv wired to its own unit. Plus the
# shared backup credentials, for the backups, takeovers and retire steps
# (modules/apps/handover) elsewhere in this directory.
{
  lib,
  nixlab,
  config,
  pkgs,
  hostname,
  nixidyEnv,
  userVars,
  derived,
  secretsDir ? null,
  ...
}:

let
  shared = import ./common.nix {
    inherit
      lib
      nixlab
      config
      pkgs
      hostname
      nixidyEnv
      userVars
      derived
      secretsDir
      ;
  };
  inherit (shared)
    mine
    b
    creds
    needsCreds
    unitOf
    unitName
    unitKnown
    withEnv
    secretName
    secretFile
    ;
in
{
  config = lib.mkMerge [
    (lib.mkIf (mine != [ ]) {
      # Their Secrets, from the same files the cluster gets.
      sops.secrets = lib.listToAttrs (
        lib.concatMap (
          a:
          lib.mapAttrsToList (
            var: ref:
            lib.nameValuePair (secretName a var) {
              sopsFile = secretFile a.namespace ref.secret;
              format = "yaml";
              key = "stringData/${ref.key}";
            }
          ) a.secretEnv
          # Keys as files (a catalog entry's secrets): root's, at
          # /run/secrets/<name>, where its app.secretFiles points. A
          # new value restarts its main unit (on Kubernetes its pod
          # rolls).
          ++ lib.mapAttrsToList (
            n: ref:
            lib.nameValuePair n {
              sopsFile = secretFile a.namespace ref.secret;
              format = "yaml";
              key = "stringData/${ref.key}";
              restartUnits = [ (unitOf a) ];
            }
          ) a.secretFiles
        ) mine
      );
      sops.templates = lib.listToAttrs (
        map (
          a:
          lib.nameValuePair "native-${a.name}.env" {
            content = lib.concatStrings (
              lib.mapAttrsToList (var: _: "${var}=${config.sops.placeholder.${secretName a var}}\n") a.secretEnv
            );
          }
        ) (lib.filter (a: a.secretEnv != { }) mine)
      );

      # A NixOS-module app's env and secretEnv go to its unit (unitOf),
      # when its module has one it can be: named like the app, or with
      # its state (the assertion for this is in ./assertions.nix).
      systemd.services = lib.listToAttrs (
        map (
          a:
          lib.nameValuePair (unitName a) {
            environment = a.env;
            serviceConfig.EnvironmentFile = lib.optional (
              a.secretEnv != { }
            ) config.sops.templates."native-${a.name}.env".path;
          }
        ) (lib.filter unitKnown withEnv)
      );
    })

    # The shared backup credentials (secrets/k8s/_shared/backup-credentials.yaml):
    # for the backups, takeovers and retire steps here.
    (lib.mkIf needsCreds {
      sops.secrets = lib.genAttrs [ "native-restic-password" "native-s3-key-id" "native-s3-secret" ] (n: {
        sopsFile = creds;
        format = "yaml";
        key =
          "stringData/"
          + {
            native-restic-password = "RESTIC_PASSWORD";
            native-s3-key-id = "AWS_ACCESS_KEY_ID";
            native-s3-secret = "AWS_SECRET_ACCESS_KEY";
          }
          .${n};
      });
      sops.templates."native-restic-s3.env".content = ''
        AWS_ACCESS_KEY_ID=${config.sops.placeholder.native-s3-key-id}
        AWS_SECRET_ACCESS_KEY=${config.sops.placeholder.native-s3-secret}
        AWS_DEFAULT_REGION=${b.appsRepository.region}
      '';
    })
  ];
}
