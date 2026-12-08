# The VM tests' S3 target: MinIO on a machine of its own (s3, 192.168.1.1
# on the test network), with root's keys the prune key and a user with the
# writer policy the cluster's key (secrets.yaml's test values). A test takes
# it as extraNodes.s3 = s3.node and startFirst = s3.ready: the s3 machine
# boots, and its bucket, policy and user are set up, before the others
# start. In production the S3 target exists before nixlab; here a node that
# boots alongside it would reach it half set up (the user there, its policy
# not yet attached: Access Denied), and a native app's takeover at boot
# can't write its handover marker then.
{ pkgs }:

let
  # MinIO's client on the s3 machine: root (alias root) and the cluster's
  # key (alias writer).
  mc = "${pkgs.minio-client}/bin/mc --config-dir /root/.mc";
  # The cluster's key: everything but deleting, restic's lock files aside.
  writerPolicy = pkgs.writeText "writer.json" (
    builtins.toJSON {
      Version = "2012-10-17";
      Statement = [
        {
          Effect = "Allow";
          Action = [
            "s3:ListBucket"
            "s3:GetBucketLocation"
          ];
          Resource = [ "arn:aws:s3:::homelab-backup" ];
        }
        {
          Effect = "Allow";
          Action = [
            "s3:GetObject"
            "s3:PutObject"
          ];
          Resource = [ "arn:aws:s3:::homelab-backup/*" ];
        }
        {
          Effect = "Allow";
          Action = [ "s3:DeleteObject" ];
          Resource = [ "arn:aws:s3:::homelab-backup/*/locks/*" ];
        }
      ];
    }
  );
in
{
  inherit mc;

  node = {
    services.minio = {
      enable = true;
      # Marked insecure (known vulnerabilities, upstream gone source-only):
      # fine for a throwaway test machine on the test network.
      package = pkgs.minio.overrideAttrs (o: {
        meta = o.meta // {
          knownVulnerabilities = [ ];
        };
      });
      rootCredentialsFile = pkgs.writeText "minio-root" ''
        MINIO_ROOT_USER=minio-admin
        MINIO_ROOT_PASSWORD=minio-admin-secret
      '';
    };
    systemd.services.minio-setup = {
      wantedBy = [ "multi-user.target" ];
      after = [ "minio.service" ];
      requires = [ "minio.service" ];
      # mc finds its config directory through the home directory (getent),
      # which a unit's PATH doesn't have: give it one.
      path = [ pkgs.getent ];
      environment.MC_CONFIG_DIR = "/var/lib/minio-setup/mc";
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
      };
      script = ''
        for _ in $(seq 60); do
          ${mc} alias set root http://localhost:9000 minio-admin minio-admin-secret && break
          sleep 1
        done
        ${mc} mb --ignore-existing root/homelab-backup
        ${mc} admin policy create root writer ${writerPolicy}
        ${mc} admin user add root volsync-test volsync-test-secret
        # (Attached already: after a reboot.)
        ${mc} admin policy attach root writer --user volsync-test || ${mc} admin user info root volsync-test | grep -q writer
        ${mc} alias set writer http://localhost:9000 volsync-test volsync-test-secret
      '';
    };
    networking.firewall.allowedTCPPorts = [ 9000 ];
  };

  # mkVmTest's startFirst: the s3 machine up, with its bucket and keys,
  # before the other machines boot.
  ready = [
    {
      on = "s3";
      waitForUnit = "minio-setup.service";
    }
  ];
}
