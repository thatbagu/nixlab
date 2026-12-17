# Builds the nixlab.nativeApp entry for a composeApp running natively
# under Podman on one node. Used by lib/apps/compose-app/default.nix
# (runtime = "native").
{
  lib,
  common,
  nativeSettings,
  args,
  name,
  namespace,
  host,
  port,
  services,
  main,
  mainService,
  others,
  appPort,
  extraHosts,
  svcFns,
}:
let
  inherit (svcFns)
    userOf
    capName
    envOf
    words
    tmpfsOf
    check
    nativeVolumes
    devicesOf
    ;

  # Natively: the same keys as Podman options.
  podmanOptionsOf =
    svc:
    let
      s = services.${svc};
      u = userOf svc;
    in
    lib.optional (u != null) "--user=${u.raw}"
    ++ lib.optional (s ? working_dir) "--workdir=${s.working_dir}"
    ++ map (c: "--cap-add=${capName c}") (s.cap_add or [ ])
    ++ map (c: "--cap-drop=${capName c}") (s.cap_drop or [ ])
    ++ map (t: "--tmpfs=${t.raw}") (tmpfsOf svc);

  # Natively: the entrypoint and arguments as one command, or the
  # arguments alone (the image's entrypoint stays).
  nativeCommand =
    svc:
    let
      s = services.${svc};
    in
    if s ? entrypoint then
      words s.entrypoint ++ (if s ? command then words s.command else [ ])
    else
      null;
  nativeArgs =
    svc:
    let
      s = services.${svc};
    in
    if !(s ? entrypoint) && s ? command then words s.command else null;
  # Natively, the node's side of the first ports entry ("8080:80" ->
  # 8080; "80" -> the container's port): where the gateway reaches it.
  hostPort =
    let
      p = lib.head (mainService.ports or [ appPort ]);
    in
    if lib.isString p && lib.length (lib.splitString ":" p) >= 2 then
      lib.toInt (lib.elemAt (lib.reverseList (lib.splitString ":" p)) 1)
    else if lib.isAttrs p && p ? published then
      lib.toInt (toString p.published)
    else
      appPort;
  extra = nativeSettings {
    who = "nixlab.composeApp ${name}";
    inherit args;
    own = common.nativeOwn ++ [
      "file"
      "service"
      "volumeSizes"
      "devices"
    ];
  };
in
common.nativeApp {
  inherit
    name
    namespace
    host
    args
    ;
  settings = extra;
  entry = {
    inherit name namespace host;
    inherit (args) node;
    inherit (extra) responseHeaders routeRules;
    podmanOptions =
      extra.podmanOptions ++ podmanOptionsOf main ++ map (h: "--add-host=${h.host}:${h.ip}") extraHosts;
    devices = devicesOf main ++ args.devices or [ ];
    port = if port != null then port else hostPort;
    containerPort = appPort;
    inherit (mainService) image;
    command = nativeCommand main;
    args = nativeArgs main;
    env = envOf main // common.envValues (args.env or { });
    secretEnv = args.secretEnv or { };
    volumes = nativeVolumes main;
    sidecars = lib.genAttrs others (
      svc:
      assert check svc;
      {
        inherit (services.${svc}) image;
        env = envOf svc;
        command = nativeCommand svc;
        args = nativeArgs svc;
        volumes = nativeVolumes svc;
        podmanOptions = podmanOptionsOf svc;
      }
    );
    hostAliases = lib.attrNames services;
    # Its data (the named volumes) on the node, or on the NAS.
    stateOn = args.stateOn or "node";
  }
  // lib.optionalAttrs (args ? syncWave) { inherit (args) syncWave; };
}
