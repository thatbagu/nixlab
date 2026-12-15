# One app, two ways to run it: on Kubernetes (like nixlab.webApp), or
# natively on a node, as a NixOS service (`nixos`) or a Podman container
# (`image`). Either way it gets a route at `host` with a certificate, a
# DNS name, its Secrets, and its `state` kept and backed up. Switching is
# `runtime`: with per-app backups on and a `node`, its data goes along
# (modules/apps/handover/app.nix: the side it leaves hands it over, the side it reaches
# takes it before the app starts).
#   { nixlab, ... }: nixlab.app {
#     name = "jellyfin"; host = "jellyfin.${nixlab.vars.domain}"; port = 8096;
#     image = "docker.io/jellyfin/jellyfin:10.11.0";
#     state = { "/config" = "5Gi"; };
#     runtime = "native"; node = "mymaster";
#   }
{
  lib,
  vars,
  common,
  nativeSettings,
  webApp,
  handover,
}:

{
  name,
  port,
  host ? "${name}.${vars.domain}", # null: no route
  namespace ? name,
  image ? null, # the container: Kubernetes, or Podman natively
  nixos ? null, # native only: a NixOS module running it instead of `image`
  unit ? null, # with nixos: its main systemd service, when not named like the app (lib/native-state.nix unitOf)
  secretFiles ? { }, # native: { <sops-nix name> = { secret; key; }; }: files on its node from its Secrets (a catalog entry's secrets)
  state ? { }, # { "/config" = "5Gi"; }: its data (Kubernetes: volume sizes)
  env ? { },
  secretEnv ? { }, # { VAR = { secret; key; }; }
  secrets ? { }, # as nixlab.webApp's (made by nix run .#secrets -- sync)
  runtime ? "kubernetes", # or "native"
  node ? null, # native: the node (hostname) it runs on
  stateOn ? "node", # native: "nas" keeps `state` on the NAS (NFS)
  noBackup ? [ ], # state paths kept but not backed up (a database's live files, dumped elsewhere)
  devices ? [ ], # [ "/dev/ttyUSB0" ]: host devices (on `node`)
  syncWave ? 4,
  keepOldData ? true, # switching runtime: keep the side it left's data (false: deleted once handed over)
  fresh ? false, # switching runtime: don't hand its data over (each side starts with what it has)
  # (The catalog's: where each state path is on Kubernetes, for the
  # repositories' names; the node its native side has, on Kubernetes.)
  stateMap ? { },
  handoverNode ? node,
  # (Whether it can run either way: with an image, or as the catalog says.)
  twoSided ? image != null,
  ...
}@args:
assert common.runtimeChecks {
  who = "nixlab.app ${name}";
  inherit runtime;
  # (On Kubernetes, stateOn says where its native data was: handed over
  # from the NAS.)
  args = if runtime == "kubernetes" then removeAttrs args [ "stateOn" ] else args;
};
assert lib.assertMsg (runtime == "native" || image != null)
  "nixlab.app ${name}: on Kubernetes it needs an image: image = nixlab.images.<name> (pinned in pins/default.nix), or runtime = \"native\" with a nixos module";
assert lib.assertMsg (runtime == "kubernetes" || image != null || nixos != null)
  "nixlab.app ${name}: native apps need an image or a nixos module: set image = nixlab.images.<name> (pinned in pins/default.nix), or nixos = { ... }";
let
  inherit (import ../names.nix { inherit lib; }) uidOwner;
  # Its data between the runtimes (null: not handed over).
  handed = handover.entryOf {
    inherit
      name
      namespace
      runtime
      stateOn
      state
      stateMap
      noBackup
      keepOldData
      nixos
      image
      ;
    fresh = fresh || !twoSided;
    node = handoverNode;
    owner = args.runAsUser or null;
    kubeOwner =
      if (args.runAsUser or null) != null then
        uidOwner args.runAsUser
      else if (args.labels or { })."nixlab.dev/kind" or null == "nixos-image" then
        "systemd"
      else
        "";
  };
  pod = handover.podArgs handed;
  handoverArgs = [
    "keepOldData"
    "fresh"
    "stateMap"
    "handoverNode"
    "twoSided"
  ];
in
if runtime == "kubernetes" then
  assert lib.assertMsg (
    !(args ? storage)
  ) "nixlab.app ${name}: its volumes are state (state = { \"/data\" = \"1Gi\"; }), not storage";
  lib.recursiveUpdate (webApp (
    removeAttrs args (
      [
        "runtime"
        "nixos"
        "unit"
        "secretFiles"
        "state"
        "stateOn"
        "noBackup"
      ]
      ++ handoverArgs
    )
    // {
      inherit image node devices;
      storage = state;
      storageNoBackup = noBackup;
    }
    // lib.optionalAttrs (pod != { }) {
      initContainers = pod.initContainers ++ (args.initContainers or [ ]);
      labels = (args.labels or { }) // pod.labels;
    }
  )) { nixlab.handovers = lib.optionalAttrs (handed != null) { ${name} = handed; }; }
else
  let
    extra = nativeSettings {
      who = "nixlab.app ${name}";
      inherit args;
      container = nixos == null;
      own =
        common.nativeOwn
        ++ [
          "image"
          "nixos"
          "unit"
          "secretFiles"
          "state"
          "noBackup"
        ]
        ++ handoverArgs;
    };
  in
  lib.recursiveUpdate (common.nativeApp {
    inherit
      name
      namespace
      host
      args
      ;
    settings = extra;
    entry = {
      inherit
        name
        namespace
        node
        port
        host
        image
        nixos
        unit
        syncWave
        secretEnv
        secretFiles
        ;
      inherit (extra)
        podmanOptions
        owner
        responseHeaders
        routeRules
        ;
      command = args.command or null;
      args = args.args or null;
      inherit
        stateOn
        devices
        noBackup
        stateMap
        ;
      env = common.envValues env;
      state = lib.attrNames state;
    };
  }) { nixlab.handovers = lib.optionalAttrs (handed != null) { ${name} = handed; }; }
