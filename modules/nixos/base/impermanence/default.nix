{
  lib,
  config,
  username,
  inputs,
  ...
}:

let
  inherit (lib) mkOption types;

  # A path's permissions (impermanence's own fields: user, group, mode),
  # all optional - unset keeps impermanence's own default (root:root,
  # 0755) instead of writing it out.
  entryType = types.submodule {
    options = {
      user = mkOption {
        type = types.nullOr types.str;
        default = null;
        description = "Its owner (impermanence's own default, root, when unset).";
      };
      group = mkOption {
        type = types.nullOr types.str;
        default = null;
        description = "Its group (impermanence's own default, root, when unset).";
      };
      mode = mkOption {
        type = types.nullOr types.str;
        default = null;
        description = "Its mode (impermanence's own default, 0755, when unset).";
      };
    };
  };

  perms =
    e:
    lib.optionalAttrs (e.user != null) { inherit (e) user; }
    // lib.optionalAttrs (e.group != null) { inherit (e) group; }
    // lib.optionalAttrs (e.mode != null) { inherit (e) mode; };

  # A keyed entry (path = entryType), as impermanence's own directories/
  # files list takes it: bare when nothing overrides its defaults, the
  # attrset it expects otherwise (a file's permissions are its parent
  # directory's, impermanence's own parentDirectory).
  toDirectory = path: e: if perms e == { } then path else { directory = path; } // perms e;
  toFile =
    path: e:
    if perms e == { } then
      path
    else
      {
        file = path;
        parentDirectory = perms e;
      };

  # Every keyed entry (nixlab.persist.directories/files), sorted by path
  # (attrNames already enumerates lexicographically - Nix's own attrset
  # order, not insertion order - so this is for clarity, not correctness):
  # what moving a module between files mustn't reorder.
  render = toEntry: entries: map (p: toEntry p entries.${p}) (lib.attrNames entries);
in
{
  options.nixlab.persist = {
    directories = mkOption {
      type = types.attrsOf entryType;
      default = { };
      description = ''
        Directories environment.persistence."/persist" persists, keyed by
        path: the same path declared by more than one module merges into
        one when they agree on user/group/mode, and fails loudly, naming
        both definitions, when they don't (a plain NixOS option merge; no
        custom check). Rendered, sorted by path, into
        environment.persistence."/persist".directories by this module
        alone (modules/nixos/base/impermanence), so moving another module
        between files never reorders that list (and the derivations that
        read it) along with it.
      '';
    };
    files = mkOption {
      type = types.attrsOf entryType;
      default = { };
      description = ''
        Files environment.persistence."/persist" persists, keyed by path:
        merged and rendered sorted by path the same way as
        nixlab.persist.directories (this module alone).
      '';
    };
  };

  config = {
    fileSystems."/persist".neededForBoot = true;

    nixlab.persist.directories =
      lib.genAttrs [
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

        "/etc/rancher"

        "/var/lib/chrony"
        "/var/lib/sysctl"
      ] (_: { })
      // {
        "/var/lib/longhorn".mode = "0700";
      };

    nixlab.persist.files = lib.genAttrs [
      "/etc/machine-id"
      "/etc/adjtime"
    ] (_: { });

    environment.persistence."/persist" = {
      hideMounts = true;
      directories = render toDirectory config.nixlab.persist.directories;
      files = render toFile config.nixlab.persist.files;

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
  };
}
