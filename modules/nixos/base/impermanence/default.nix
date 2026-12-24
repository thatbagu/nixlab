{
  lib,
  config,
  username,
  inputs,
  ...
}:
{
  fileSystems."/persist".neededForBoot = true;
  environment.persistence."/persist" = {
    hideMounts = true;
    directories = [
      "/etc/nixos"
      "/var/log"
      "/var/lib/nixos"
      "/var/lib/systemd/coredump"

      "/etc/NetworkManager/system-connections"
      "/var/lib/NetworkManager"

      "/var/lib/systemd"

      "/var/lib/btrfs"
      "/var/cache/btrfs"

      "/var/lib/docker"
      "/var/lib/containers"
      "/var/lib/kubelet"
      "/var/lib/rancher/k3s"
      "/var/lib/csi"
      {
        directory = "/var/lib/longhorn";
        mode = "0700";
      }

      "/etc/rancher"

      "/var/lib/chrony"
      "/var/lib/sysctl"
    ];
    files = [
      "/etc/machine-id"
      "/etc/adjtime"
    ];

    users.${username} = {
      directories = [
        "Code"
        "Documents"
        {
          directory = ".gnupg";
          mode = "0700";
        }
        {
          directory = ".ssh";
          mode = "0700";
        }
        {
          directory = ".config/sops";
          mode = "0700";
        }
        ".local/share/direnv"
        ".config"
        ".local"
      ];
    };
  };
  programs.fuse.userAllowOther = true;

  # DynamicUser's shared /var/lib/private root (every DynamicUser
  # service's own state lives under it - natively, AdGuard's and
  # Technitium DNS Server's) has to stay 0700, root only, or systemd
  # refuses to start a service there outright, no fixup of its own
  # ("Directory ... already exists, but has mode ... too permissive
  # ..., refusing", STATE_DIRECTORY/"File exists" at start). Every
  # directory persisted above ends up with its own ancestors chmod'd to
  # this module's own default (0755, impermanence's own
  # create-directories.bash, `defaultPerms`) on every activation, parent
  # directories included, whichever app's own entry asked for one:
  # /var/lib/private ends up 0755 the moment any DynamicUser app's own
  # persisted directory is (re)created, breaking the next one to start
  # (AdGuard, then Technitium DNS Server, or either on its own after a
  # fresh boot where a prior generation ran one already -
  # vm-dns-provider-switch's "blocky to technitium" hop). A tmpfiles "z"
  # rule (adjusts an existing path, never creates one: a boot with
  # neither active yet is a no-op) fixes it at boot, ordered before any
  # mount unit or DynamicUser service starts - but `switch-to-
  # configuration` (test or real) never reruns systemd-tmpfiles-resetup
  # on its own, only the activation script below, which runs impermanence's
  # own createPersistentStorageDirs (the thing that corrupts the mode in
  # the first place) on every switch too, right before any changed unit
  # (re)starts: an activation script ordered after it, fixing the mode
  # back up a second time, every switch, not only at boot. Generic, not
  # either app's own module's: both share this one root.
  systemd.tmpfiles.rules = [ "z /var/lib/private 0700 root root -" ];
  system.activationScripts."nixlab-dynamicuser-private-perms" = {
    deps = [ "createPersistentStorageDirs" ];
    text = "chmod 0700 /var/lib/private 2>/dev/null || true";
  };
}
