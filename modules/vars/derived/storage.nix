# Storage and backups settings nixlab derives. Split from the old
# modules/vars/derived.nix (see default.nix).
{
  lib,
  config,
  nixlab,
  ...
}:

let
  common = import ./common.nix { inherit lib config nixlab; };
  inherit (common)
    str
    raw
    d
    withoutNulls
    s3
    nfs
    backupChecks
    failed
    ;
in
{
  options._nixlab.derived = {
    storageClass = str "The storage class persistent volumes use.";
    backups = raw "backups, with the target parsed: isS3, isNfs, nfsServer, nfsPath, offsiteParsed, needsS3Keys, s3EndpointInUse, appsRepository, s3Location, etcdSnapshots, needsMaintenance, keysFile, errors.";
    monitoring = raw "monitoring (unset settings left out).";
  };

  config._nixlab.derived = {
    storageClass = if d.layers.longhorn then "longhorn" else "local-path";
    backups =
      let
        b = withoutNulls config.backups;
      in
      b
      // {
        isS3 = s3 b.target != null;
        isNfs = nfs != null;
        nfsServer = if nfs != null then builtins.elemAt nfs 0 else null;
        nfsPath = if nfs != null then builtins.elemAt nfs 1 else null;
        offsiteParsed = s3 b.offsite.target;
        # S3 keys are needed for an S3 target or the off-site copy.
        needsS3Keys = b.enable && (s3 b.target != null || b.offsite.enable);
        # Endpoint for whichever S3 the keys belong to ("" = AWS).
        s3EndpointInUse = if s3 b.target != null then b.s3Endpoint else b.offsite.s3Endpoint;
        # Where per-app backups go: a restic repository per volume under
        # <target>/volsync/, on the S3 target, or the off-site one.
        appsRepository =
          let
            t = d.backups.s3Location;
          in
          if t == null then
            null
          else
            {
              base = "s3:${t.host}/${t.root}/volsync";
              inherit (t) region;
            };
        # The S3 bucket nixlab's S3 backups go to: the target, or the off-site
        # one (null: neither is S3).
        s3Location =
          let
            t =
              if s3 b.target != null then
                {
                  p = s3 b.target;
                  e = b.s3Endpoint;
                }
              else if b.offsite.enable && s3 b.offsite.target != null then
                {
                  p = s3 b.offsite.target;
                  e = b.offsite.s3Endpoint;
                }
              else
                null;
            bucket = builtins.elemAt t.p 0;
            region = builtins.elemAt t.p 1;
            path = builtins.elemAt t.p 2;
          in
          if t == null then
            null
          else
            {
              inherit bucket region path;
              endpoint = t.e;
              host = if t.e == "" then "s3.${region}.amazonaws.com" else t.e;
              # <bucket>/<path>
              root = lib.concatStringsSep "/" (
                lib.filter (x: x != "") [
                  bucket
                  path
                ]
              );
            };
        # k3s' etcd snapshots to S3 (backups.etcd): with embedded etcd (not
        # SQLite: profile = "single") and an S3 location; null otherwise.
        etcdSnapshots =
          let
            t = d.backups.s3Location;
            # k3s takes the endpoint as host[:port], and plain HTTP apart.
            m = builtins.match "(https?)://([^/]+)/?" t.endpoint;
          in
          if b.etcd.enable && (b.enable || b.apps.enable) && t != null && d.kube && !d.single then
            {
              inherit (t) bucket region;
              folder = lib.concatStringsSep "/" (
                lib.filter (x: x != "") [
                  t.path
                  "etcd"
                ]
              );
              endpoint =
                if t.endpoint == "" then
                  ""
                else if m == null then
                  t.endpoint
                else
                  builtins.elemAt m 1;
              insecure = m != null && builtins.elemAt m 0 == "http";
              inherit (b.etcd) schedule retain;
            }
          else
            null;
        # The master's backup maintenance (nixos/cluster/backup-safety.nix):
        # restic check, what's off-site, pruning with appendOnly.
        needsMaintenance =
          b.apps.enable || (b.enable && b.offsite.enable) || d.backups.etcdSnapshots != null;
        # The secrets/k8s/ file with the cluster's S3 keys, which the master
        # reads too (without appendOnly): per-app backups' shared one, or
        # Longhorn's.
        keysFile =
          if b.apps.enable then
            "_shared/backup-credentials"
          else if d.backups.needsS3Keys then
            "longhorn-system/backup-s3"
          else
            null;
        # Configuration mistakes; the backups module refuses to render with any.
        errors = failed backupChecks;
      };
    monitoring = withoutNulls config.monitoring;
  };
}
