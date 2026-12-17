# Builds the nixlab.webApp call for a composeApp on Kubernetes: the main
# service as the webApp itself, the others as sidecars in the same pod.
# Used by lib/apps/compose-app/default.nix (runtime = "kubernetes").
{
  lib,
  common,
  webApp,
  args,
  name,
  namespace,
  host,
  volumeSizes,
  services,
  main,
  mainService,
  others,
  mainVolumes,
  named,
  appPort,
  svcFns,
}:
let
  inherit (svcFns)
    userOf
    capName
    envOf
    words
    volumesOf
    tmpfsOf
    check
    claimOf
    extraHostsOf
    devicesOf
    ;

  # On Kubernetes: the container fields a service's keys become
  # (its tmpfs mounts aside).
  k8sFields =
    svc:
    let
      s = services.${svc};
      u = userOf svc;
      securityContext =
        lib.optionalAttrs (u != null) (
          {
            runAsUser = u.uid;
          }
          // lib.optionalAttrs (u.gid != null) { runAsGroup = u.gid; }
        )
        // lib.optionalAttrs (s ? cap_add || s ? cap_drop) {
          capabilities =
            lib.optionalAttrs (s ? cap_add) { add = map capName s.cap_add; }
            // lib.optionalAttrs (s ? cap_drop) { drop = map capName s.cap_drop; };
        };
    in
    lib.optionalAttrs (s ? working_dir) { workingDir = s.working_dir; }
    // lib.optionalAttrs (securityContext != { }) { inherit securityContext; };
  tmpfsMounts =
    svc:
    map (t: {
      name = t.volume;
      mountPath = t.path;
    }) (tmpfsOf svc);
  tmpfsVolumes = lib.concatMap (
    svc:
    map (t: {
      name = t.volume;
      emptyDir = {
        medium = "Memory";
      }
      // lib.optionalAttrs (t.sizeLimit != null) { inherit (t) sizeLimit; };
    }) (tmpfsOf svc)
  ) (lib.attrNames services);
  # Every service's extra_hosts (one network: the pod's, or the app
  # container's, which the others join).
  extraHosts = lib.concatMap extraHostsOf (lib.attrNames services);

  sidecar =
    svc:
    let
      s = services.${svc};
    in
    assert check svc;
    {
      name = common.dnsLabel svc;
      inherit (s) image;
      env = lib.mapAttrsToList (n: v: {
        name = n;
        value = v;
      }) (envOf svc);
      volumeMounts = map volumeMount (volumesOf svc) ++ tmpfsMounts svc;
    }
    // lib.optionalAttrs (s ? entrypoint) { command = words s.entrypoint; }
    // lib.optionalAttrs (s ? command) { args = words s.command; }
    # (webApp's allowPrivilegeEscalation = false is replaced by a
    # sidecar's own securityContext: kept here.)
    // lib.recursiveUpdate { securityContext.allowPrivilegeEscalation = false; } (k8sFields svc);

  volumeMount =
    v:
    {
      name = claimOf v.source;
      mountPath = v.target;
    }
    // lib.optionalAttrs v.readOnly { readOnly = true; };

  # A service's user owns nothing on a new volume (its root is root's):
  # the pod's fsGroup gives the volumes to its group (every container
  # in the pod is in it), the app's service's first, else another's
  # that mounts one.
  fsGroup =
    let
      users = lib.filter (svc: userOf svc != null && volumesOf svc != [ ]) ([ main ] ++ others);
      u = userOf (lib.head users);
    in
    if users == [ ] then
      null
    else if u.gid != null then
      u.gid
    else
      u.uid;
  # The services' names in the pod's /etc/hosts: Kubernetes takes DNS
  # names only (lowercase; "db_1" can't be one: it's reached by its
  # address, 127.0.0.1, instead).
  aliases = lib.filter (
    n:
    builtins.match "[a-z0-9]([-a-z0-9]*[a-z0-9])?(\\.[a-z0-9]([-a-z0-9]*[a-z0-9])?)*" n != null
    || lib.warn "nixlab.composeApp ${name}: service ${n} can't be reached by its name on Kubernetes (a host name has lowercase letters, digits, '-' and '.' only): rename it, or reach it at 127.0.0.1" false
  ) (map lib.toLower (lib.attrNames services));
in
webApp (
  removeAttrs args [
    "file"
    "service"
    "volumeSizes"
    "runtime"
    "stateOn"
  ]
  // {
    inherit name namespace host;
    inherit (mainService) image;
    port = appPort;
    env = envOf main // (args.env or { });
    # Each named volume is a claim ("<name>-<volume>"), mounted where each
    # service has it (services may share one).
    claims = lib.genAttrs named (vol: volumeSizes.${vol} or "1Gi") // args.claims or { };
    mounts =
      lib.listToAttrs (
        map (v: lib.nameValuePair v.target v.source) (lib.filter (v: !v.readOnly) mainVolumes)
      )
      // args.mounts or { };
    sidecars = map sidecar others ++ args.sidecars or [ ];
    hostAliases = [
      {
        ip = "127.0.0.1";
        hostnames = aliases;
      }
    ]
    ++ map (h: {
      inherit (h) ip;
      hostnames = [ h.host ];
    }) extraHosts
    ++ args.hostAliases or [ ];
    devices = devicesOf main ++ args.devices or [ ];
    extraVolumes = tmpfsVolumes ++ args.extraVolumes or [ ];
    # (Read-only volumes: mounts has no read-only ones.)
    extraMounts =
      map volumeMount (lib.filter (v: v.readOnly) mainVolumes)
      ++ tmpfsMounts main
      ++ args.extraMounts or [ ];
    container = lib.recursiveUpdate (k8sFields main) (args.container or { });
    pod = lib.recursiveUpdate (lib.optionalAttrs (fsGroup != null) {
      securityContext = {
        inherit fsGroup;
        # (Not every file on every start: when the volume's root
        # isn't the group's yet.)
        fsGroupChangePolicy = "OnRootMismatch";
      };
    }) (args.pod or { });
  }
  // lib.optionalAttrs (mainService ? entrypoint) { command = words mainService.entrypoint; }
  // lib.optionalAttrs (mainService ? command) { args = words mainService.command; }
)
