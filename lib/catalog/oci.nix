# A catalog app's NixOS configuration as a container image that boots it
# under real systemd: a NixOS system (boot.isContainer) whose entrypoint is
# its init, in a pod without privileges. Used on Kubernetes for an entry
# without a Kubernetes side of its own, when you allow it
# (apps.<name>.nixosImage: modules/k8s/catalog.nix).
#
# What it takes from the node: a containerd runtime whose containers get a
# writable cgroup (theirs only: cgroup namespace and nsdelegate), so systemd
# can run its units in it (containerdRuntime, written on every Kubernetes
# node: modules/nixos/cluster/k3s.nix), and a RuntimeClass naming it. The
# pod keeps the default capabilities plus CAP_SYS_ADMIN (added back only for
# this RuntimeClass's pods: modules/apps/catalog.nix's fallbackImage - a unit
# with a non-root User= and almost any common hardening setting needs it,
# and CAP_SETPCAP, just to keep running once it drops root, not to set up
# anything real), no privilege escalation and the RuntimeDefault seccomp
# profile, so systemd still can't set up what needs more than that: the
# settings in `refused` (a unit using one is refused at build time) and
# PrivateUsers (turned off for every unit: base).
#
# CAP_SYS_ADMIN inside a pod's own user namespace is nothing like
# CAP_SYS_ADMIN on the host's: Kubernetes gives the pod its own (spec.hostUsers
# = false, modules/apps/catalog.nix's fallbackImage), mapping its root to an
# unprivileged range on the node, so the capability (and anything a nested
# mount namespace does with it) is confined there - never real root on the
# node. Kubernetes' own user namespaces are beta, on by default since 1.33
# (UserNamespacesSupport), and this RuntimeClass still runs the same runc
# (io.containerd.runc.v2) every other pod does, which supports them; the
# only real requirements are the containerd and kernel versions k3s and the
# nodes already clear by a wide margin (k3s 1.35 bundles containerd >= 2.1,
# nodes run whatever kernel nixpkgs currently ships, both well past
# containerd 2.0 and Linux 6.3, the idmapped-overlayfs-mount floor). Were
# that ever not true on some future pin, the alternative is neutralising the
# image's own sandboxing directives instead (a systemd drop-in turning off
# PrivateTmp/ProtectSystem/... for its units, documented as "the pod is the
# sandbox"), with no capability added at all - not needed here.
{ lib }:

rec {
  # The name of an app's image (its tag: catalog.nix tagOf).
  repository = name: "docker.io/nixlab-catalog/${name}";

  # The images' own stateVersion, not their node's: the render tags an
  # image without knowing which node builds it, and its pod moves between
  # nodes (each builds it), so what's in it can't depend on the node's
  # settings. (Changing it changes oci.nix, so every image's tag.)
  imageStateVersion = "24.05";

  # The RuntimeClass and containerd runtime the pods run with.
  runtimeClass = "nixlab-systemd";

  # The containerd runtime, as a k3s drop-in (k3s 1.35 imports
  # <data-dir>/agent/etc/containerd/config-v3.toml.d/*.toml): runc, with a
  # writable cgroup for the container (containerd 2.x, cgroup v2).
  containerdRuntime = ''
    [plugins.'io.containerd.cri.v1.runtime'.containerd.runtimes.${runtimeClass}]
      runtime_type = "io.containerd.runc.v2"
      cgroup_writable = true
    [plugins.'io.containerd.cri.v1.runtime'.containerd.runtimes.${runtimeClass}.options]
      SystemdCgroup = true
  '';

  # The RuntimeClass object (platform: modules/k8s/catalog.nix).
  runtimeClassObject = {
    apiVersion = "node.k8s.io/v1";
    kind = "RuntimeClass";
    metadata.name = runtimeClass;
    handler = runtimeClass;
  };

  # Unit settings systemd can't apply without CAP_SYS_ADMIN (each needs a
  # mount namespace, which it can't skip for them; BindPaths only when it
  # binds one path onto another). Others needing one are skipped by systemd
  # in a container (ProtectSystem, PrivateTmp, ...): the pod's isolation
  # holds instead.
  refused = [
    "DynamicUser"
    "TemporaryFileSystem"
    "BindPaths"
    "BindReadOnlyPaths"
    "RootDirectory"
    "RootImage"
    "MountImages"
    "ExtensionImages"
    "ExtensionDirectories"
  ];

  # The refused settings a NixOS configuration's services use, as messages
  # naming the unit and the setting.
  problems =
    name: config:
    let
      words = v: lib.filter (w: w != "") (lib.splitString " " (toString v));
      values = v: lib.concatMap words (lib.toList v);
      # A bind of a path onto itself needs no mount namespace.
      moves =
        v:
        lib.filter (
          w:
          let
            parts = lib.splitString ":" (lib.removePrefix "+" (lib.removePrefix "-" w));
          in
          lib.length parts > 1 && lib.elemAt parts 1 != lib.head parts
        ) (values v);
      used =
        k: v:
        if k == "DynamicUser" then
          lib.elem v [
            true
            "yes"
            "true"
            "on"
            "1"
          ]
        else if
          lib.elem k [
            "BindPaths"
            "BindReadOnlyPaths"
          ]
        then
          moves v != [ ]
        else
          values v != [ ];
    in
    lib.concatLists (
      lib.mapAttrsToList (
        unit: s:
        map (
          k:
          "apps.${name} can't run as a NixOS image: ${unit}.service sets ${k}, which needs privileges the pod doesn't have (a mount namespace). Run it natively (apps.${name}.runtime = \"native\"), or override the setting (apps.${name}.native.systemd.services.${unit}.serviceConfig.${k})"
        ) (lib.filter (k: s.serviceConfig ? ${k} && used k s.serviceConfig.${k}) refused)
      ) (lib.filterAttrs (_: s: s.enable) config.systemd.services)
    );

  # What a NixOS system needs to boot under systemd in the pod (no
  # CAP_SYS_ADMIN, a writable delegated cgroup, /run and /tmp given).
  base =
    { lib, ... }:
    {
      # The RuntimeDefault seccomp profile refuses unshare(CLONE_NEWUSER)
      # without CAP_SYS_ADMIN, and systemd fails a unit with PrivateUsers.
      options.systemd.services = lib.mkOption {
        type = lib.types.attrsOf (
          lib.types.submodule { config.serviceConfig.PrivateUsers = lib.mkForce false; }
        );
      };
      config = {
        boot.isContainer = true;
        # The stage-2 init remounts /nix/store with these (CAP_SYS_ADMIN).
        boot.nixStoreMountOpts = [ ];
        # The pod's: hostname, /etc/hosts and /etc/resolv.conf (cluster DNS).
        networking.hostName = "";
        environment.etc.hosts.enable = false;
        networking.resolvconf.enable = false;
        networking.firewall.enable = false;
        networking.useDHCP = false;
        services.nscd.enable = false;
        system.nssModules = lib.mkForce [ ];
        documentation.enable = false;
        # Nothing for these to do in a pod: oomd needs the memory pressure
        # files, the store is the image's.
        systemd.oomd.enable = false;
        nix.enable = false;
        services.logrotate.enable = false;
        # Setuid wrappers do nothing with no privilege escalation, and their
        # tmpfs mount (/run/wrappers) needs CAP_SYS_ADMIN.
        security.enableWrappers = false;
        # dbus' policy names these users (their services are off here).
        users.users.systemd-timesync = {
          isSystemUser = true;
          group = "systemd-timesync";
        };
        users.groups.systemd-timesync = { };
        users.users.systemd-oom = {
          isSystemUser = true;
          group = "systemd-oom";
        };
        users.groups.systemd-oom = { };
        # systemd can't bind-mount a transient one, and dbus-broker needs one.
        environment.etc.machine-id.text = "0123456789abcdef0123456789abcdef\n";
        # The journal on the pod's console (tty: true), for kubectl logs.
        services.journald.settings.Journal = {
          ForwardToConsole = "yes";
          TTYPath = "/dev/console";
          MaxLevelConsole = "info";
        };
      };
    };

  # The NixOS system of an app's image (the evaluated configuration).
  system =
    {
      pkgs,
      nixos,
    }:
    import (pkgs.path + "/nixos/lib/eval-config.nix") {
      inherit pkgs;
      inherit (pkgs) lib;
      system = null;
      modules = [
        base
        nixos
        { system.stateVersion = imageStateVersion; }
      ];
    };

  # The image: the system's toplevel, booted by its init (systemd), stopped
  # with the signal systemd shuts down on.
  image =
    {
      pkgs,
      name,
      nixos,
      tag,
    }:
    let
      sys = system { inherit pkgs nixos; };
      bad = problems name sys.config;
      # /run is the pod's (an emptyDir): a container restarted in the same
      # pod (its liveness probe) finds the last boot's files there, which
      # systemd expects gone. Then systemd, as PID 1.
      boot = pkgs.writeShellScript "${name}-boot" ''
        ${pkgs.findutils}/bin/find /run -mindepth 1 -xdev -delete 2>/dev/null || true
        exec ${sys.config.system.build.toplevel}/init
      '';
    in
    assert lib.assertMsg (bad == [ ]) (lib.concatStringsSep "\n" bad);
    pkgs.dockerTools.buildLayeredImage {
      name = repository name;
      inherit tag;
      extraCommands = "mkdir -p -m 1777 tmp; mkdir -p run etc var";
      config = {
        Entrypoint = [ boot ];
        Env = [
          "container=docker"
          # For kubectl exec (systemd gives its units their own PATH): the
          # system's commands, e.g. kubectl exec deploy/<app> -- systemctl status.
          "PATH=/run/current-system/sw/bin:/usr/bin:/bin"
        ];
        StopSignal = "SIGRTMIN+3";
      };
    };
}
