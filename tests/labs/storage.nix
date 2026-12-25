# Storage: Longhorn vs. k3s' local-path, per-app and whole-cluster backups,
# the NAS, and disk encryption.
{
  allLayersOff,
  s3AppBackups,
  testImages,
}:

let
  # The Longhorn VM test's setup: just k3s and Longhorn, backing up to an NFS
  # share the test machine serves itself.
  longhornVmOverrides = allLayersOff // {
    longhorn.enable = true;
    backups = {
      enable = true;
      target = "nfs://192.168.1.1:/export/backups";
    };
  };

  # The per-app backup VM test: k3s' local storage (VolSync reads the volume
  # itself), an S3 target (tests/vm/s3.nix) on another machine (the test
  # network numbers machines in name order: s3 .1, tmaster .2), and an app
  # with a volume.
  appBackupsVm = {
    overrides = allLayersOff // {
      backups = {
        target = "s3://homelab-backup@us-east-1/apps";
        s3Endpoint = "http://192.168.1.1:9000";
        apps.enable = true;
      };
    };
    extraAppModules = [
      (
        { nixlab, ... }:
        nixlab.webApp {
          name = "notes";
          image = testImages.alpine;
          # Keeps a port open (webApp's readiness check connects to it).
          command = [
            "nc"
            "-lk"
            "-p"
            "80"
            "-e"
            "true"
          ];
          port = 80;
          host = null;
          storage."/data" = "1Gi";
        }
      )
    ];
  };

  variants = {
    # The Longhorn VM test's setup.
    longhorn-vm.overrides = longhornVmOverrides;
    # k3s' local-path storage instead of Longhorn.
    local-storage.overrides.longhorn.enable = false;
    backups-s3.overrides.backups = {
      enable = true;
      s3Endpoint = "https://s3.example.com";
    };
    # Per-app backups only (no Longhorn backups), with a webApp's volume and
    # one listed by hand; on Longhorn, and on local storage.
    app-backups = {
      overrides = {
        backups = {
          target = "s3://homelab-backup@auto/longhorn";
          s3Endpoint = "https://r2.example.com";
          apps = {
            enable = true;
            volumes = [ "custom/my-data" ];
          };
        };
        # A catalog app with a volume left out (its database: its dumps
        # are backed up).
        apps.nextcloud = {
          enable = true;
          nixosImage = true;
        };
      };
      extraAppModules = [ ../../template/apps/_example.nix ];
    };
    app-backups-vm = appBackupsVm;
    app-backups-local = {
      overrides = {
        longhorn.enable = false;
        backups = s3AppBackups;
      };
    };
    backups-nfs-offsite.overrides.backups = {
      enable = true;
      target = "nfs://192.168.1.10:/volume1/backups";
      offsite.enable = true;
    };
    nas.overrides.nas = {
      enable = true;
      node = "tmaster";
      pool = {
        layout = "raidz1";
        disks = [
          "/dev/sdb"
          "/dev/sdc"
          "/dev/sdd"
        ];
      };
      users = [
        "alice"
        "bob"
      ];
      shares = {
        media = {
          users = [ "alice" ];
          readOnlyUsers = [ "bob" ];
          nfs = true;
        };
        private.users = [ "alice" ];
      };
    };
    encrypted.overrides.nodes.tmaster.encrypt = true;
    encrypted-no-tpm.overrides = {
      nodes.tmaster.encrypt = true;
      diskEncryption = {
        tpm = false;
        remoteUnlock = false;
      };
    };
  };
in
{
  inherit
    longhornVmOverrides
    appBackupsVm
    variants
    ;
}
