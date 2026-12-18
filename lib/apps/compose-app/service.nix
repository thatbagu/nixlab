# Per-service helpers: reading a Compose service's fields (ports, volumes,
# environment, command, user, devices, extra_hosts, tmpfs) and checking
# that a service has nothing nixlab can't carry over. Used by
# lib/apps/compose-app/default.nix, kubernetes.nix and native.nix.
{
  lib,
  common,
  services,
  fail,
  main,
  known,
  name,
}:
let
  strings = import ../../helpers/strings.nix { inherit lib; };

  # "8080:80", "80", "127.0.0.1:8080:80/tcp", { target = 80; }: the container's port.
  containerPort =
    p:
    if lib.isAttrs p then
      p.target
    else if lib.isInt p then
      p
    else
      lib.toInt (lib.head (lib.splitString "/" (lib.last (lib.splitString ":" p))));

  parseVolume =
    svc: v:
    let
      long = lib.isAttrs v;
      parts = lib.splitString ":" v;
      source =
        if long then
          v.source or null
        else if lib.length parts >= 2 then
          lib.elemAt parts 0
        else
          null;
      target =
        if long then
          v.target
        else if lib.length parts >= 2 then
          lib.elemAt parts 1
        else
          v;
      isBind =
        source != null
        && (
          lib.hasPrefix "." source
          || lib.hasPrefix "/" source
          || lib.hasPrefix "~" source
          || (long && (v.type or "volume") == "bind")
        );
    in
    if source == null then
      fail "service ${svc}: anonymous volume ${target}: give it a name (name:${target})"
    else if isBind then
      fail "service ${svc}: bind mount ${source}:${target} isn't supported (data must live in a volume nixlab backs up): use a named volume"
    else
      {
        inherit source target;
        readOnly =
          if long then
            v.read_only or false
          else
            lib.length parts >= 3 && lib.elem "ro" (lib.splitString "," (lib.elemAt parts 2));
      };
  volumesOf = svc: map (parseVolume svc) (services.${svc}.volumes or [ ]);
  named = lib.unique (
    lib.concatMap (svc: map (v: v.source) (volumesOf svc)) (lib.attrNames services)
  );
  # Its claim, as webApp names it (a valid name as it is, any other,
  # e.g. "postgres_data", made into one: common.nix dnsLabel).
  claimOf = vol: common.dnsLabel "${name}-${vol}";
  # Natively, a volume as nixlab.nativeApps takes it.
  nativeVolumes =
    svc:
    map (v: { inherit (v) source target; } // lib.optionalAttrs v.readOnly { mode = "ro"; }) (
      volumesOf svc
    );

  envOf =
    svc:
    let
      e = services.${svc}.environment or { };
      pairs =
        if lib.isList e then
          lib.listToAttrs (
            map (
              kv:
              let
                p = strings.splitFirst "=" kv;
              in
              # (A bare NAME: null, from known.)
              p // lib.optionalAttrs (!lib.hasInfix "=" kv) { value = null; }
            ) e
          )
        else
          e;
    in
    common.envValues (lib.mapAttrs (n: v: if v == null then known.${n} or null else v) pairs);
  # A string command splits into words like a shell does: on spaces,
  # except inside '...' or "..." (as Compose does).
  words =
    c:
    if c == null then
      null
    else if lib.isList c then
      map toString c
    else
      strings.words { onUnterminated = fail "unterminated quote in command: ${c}"; } c;

  # The Compose keys nixlab carries over, and those it ignores (what
  # they do happens anyway, or doesn't matter here): any other key
  # is refused, not dropped.
  reads = [
    "image"
    "ports"
    "volumes"
    "environment"
    "entrypoint"
    "command"
    "user"
    "working_dir"
    "cap_add"
    "cap_drop"
    "extra_hosts"
    "tmpfs"
    "devices"
  ];
  ignored = [
    "build" # with an image: the image
    "depends_on" # every service starts with the pod (natively: after the app)
    "healthcheck"
    "restart" # Kubernetes and systemd restart them anyway
    "container_name"
    "labels"
    "logging"
    "expose"
    "links" # the services reach each other by name anyway
    "networks" # the services share one network
  ];
  hints = {
    privileged = "nixlab doesn't run Compose services privileged: for a device, use devices";
    network_mode = "the services share the app's network";
    pid = "each service has its own process namespace";
    ipc = "each service has its own IPC namespace";
    secrets = "use secretEnv (nixlab's Secrets)";
    configs = "put the file in a named volume, or the setting in environment";
    security_opt = "the container runs with the runtime's default profile";
    sysctls = "set them on the node (overrides.nixos)";
    ulimits = "set them on the node (overrides.nixos)";
    volumes_from = "mount the same named volume";
    shm_size = "mount a tmpfs at /dev/shm";
  };
  check =
    svc:
    let
      s = services.${svc};
      unsupported = lib.filter (k: !(lib.elem k (reads ++ ignored)) && !(lib.hasPrefix "x-" k)) (
        lib.attrNames s
      );
    in
    if s ? build && !(s ? image) then
      fail "service ${svc} is built from source (build): nixlab needs an image, push it to a registry first"
    else if s ? env_file then
      fail "service ${svc}: env_file isn't supported: put the values in environment, and secrets in secretEnv"
    else if !(s ? image) then
      fail "service ${svc} has no image: give it one (image: registry/repository:tag)"
    else if unsupported != [ ] then
      fail "service ${svc}: ${
        lib.concatMapStringsSep "; " (
          k: "${k} isn't supported" + lib.optionalString (hints ? ${k}) " (${hints.${k}})"
        ) unsupported
      }. nixlab reads ${lib.concatStringsSep ", " reads}, and ignores ${lib.concatStringsSep ", " ignored}"
    else if svc != main && s ? devices then
      fail "service ${svc}: devices go to the app's own service (${main}) only"
    else
      builtins.deepSeq [
        (userOf svc)
        (devicesOf svc)
        (extraHostsOf svc)
        (tmpfsOf svc)
      ] true;

  # user: "1000" or "1000:1000" (numbers: Kubernetes takes no names).
  userOf =
    svc:
    let
      u = toString services.${svc}.user;
      m = builtins.match "([0-9]+)(:([0-9]+))?" u;
    in
    if !(services.${svc} ? user) then
      null
    else if m == null then
      fail "service ${svc}: user \"${u}\": give it as numbers (uid, or uid:gid), as Kubernetes needs"
    else
      {
        raw = u;
        uid = lib.toInt (lib.head m);
        gid = if lib.elemAt m 2 == null then null else lib.toInt (lib.elemAt m 2);
      };
  # devices: "/dev/ttyUSB0" or "/dev/ttyUSB0:/dev/ttyUSB0" (the same path).
  devicesOf =
    svc:
    map (
      d:
      let
        p = lib.splitString ":" d;
      in
      if !(lib.isString d) then
        fail "service ${svc}: devices: write each as \"/dev/x\" (or \"/dev/x:/dev/x\")"
      else if lib.length p > 1 && lib.elemAt p 0 != lib.elemAt p 1 then
        fail "service ${svc}: device ${d}: it's mounted at its own path (${lib.head p}), not another"
      else
        lib.head p
    ) (services.${svc}.devices or [ ]);
  # extra_hosts: [ "host:ip" "host=ip" ] or { host = ip; }.
  extraHostsOf =
    svc:
    let
      h = services.${svc}.extra_hosts or [ ];
    in
    if lib.isAttrs h then
      lib.mapAttrsToList (host: ip: {
        inherit host;
        ip = toString ip;
      }) h
    else
      map (
        e:
        let
          m = builtins.match "([^:=]+)[:=]\\[?([^]]*)]?" e;
        in
        if m == null then
          fail "service ${svc}: extra_hosts entry ${e}: write it as host:ip"
        else
          {
            host = lib.head m;
            ip = lib.elemAt m 1;
          }
      ) h;
  # tmpfs: "/run" or "/run:size=64m,mode=1777", one or a list.
  tmpfsOf =
    svc:
    lib.imap0 (
      i: t:
      let
        p = strings.splitFirst ":" t;
        opts = lib.listToAttrs (
          map (strings.splitFirst "=") (lib.filter (o: o != "") (lib.splitString "," p.value))
        );
        size = builtins.match "([0-9]+)([bkmg]?)" (opts.size or "");
      in
      if !(lib.isString t) then
        fail "service ${svc}: tmpfs: write each as \"/path\" or \"/path:size=64m\""
      else if opts ? size && size == null then
        fail "service ${svc}: tmpfs ${t}: size is a number with b, k, m or g"
      else
        {
          raw = t;
          path = p.name;
          volume = common.dnsLabel "tmp-${svc}-${toString i}";
          # As a Kubernetes quantity.
          sizeLimit =
            if size == null then
              null
            else
              lib.head size
              + {
                "" = "";
                b = "";
                k = "Ki";
                m = "Mi";
                g = "Gi";
              }
              .${lib.elemAt size 1};
        }
    ) (lib.toList (services.${svc}.tmpfs or [ ]));
  capName = c: lib.removePrefix "CAP_" (lib.toUpper c);
in
{
  inherit
    containerPort
    volumesOf
    named
    claimOf
    nativeVolumes
    envOf
    words
    check
    userOf
    devicesOf
    extraHostsOf
    tmpfsOf
    capName
    ;
}
