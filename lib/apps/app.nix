# One app, two ways to run it: on Kubernetes (like nixlab.webApp), or
# natively on a node, as a NixOS service (`nixos`) or a Podman container
# (`image`). Either way it gets a route at `host` with a certificate, a
# DNS name, its Secrets, and its `state` kept and backed up. Switching is
# `runtime`; its data doesn't move along by itself yet (the declarative
# runtime switch, in a coming release, will).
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
}:

{
  name,
  port,
  host ? "${name}.${vars.domain}", # null: no route
  namespace ? name,
  image ? null, # the container: Kubernetes, or Podman natively
  nixos ? null, # native only: a NixOS module running it instead of `image`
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
  ...
}@args:
assert common.runtimeChecks {
  who = "nixlab.app ${name}";
  inherit runtime args;
};
assert lib.assertMsg (
  runtime == "native" || image != null
) "nixlab.app ${name}: on Kubernetes it needs an image";
assert lib.assertMsg (
  runtime == "kubernetes" || image != null || nixos != null
) "nixlab.app ${name}: native apps need an image or a nixos module";
if runtime == "kubernetes" then
  assert lib.assertMsg (
    !(args ? storage)
  ) "nixlab.app ${name}: its volumes are state (state = { \"/data\" = \"1Gi\"; }), not storage";
  webApp (
    removeAttrs args [
      "runtime"
      "nixos"
      "state"
      "stateOn"
      "noBackup"
    ]
    // {
      inherit image node devices;
      storage = state;
      storageNoBackup = noBackup;
    }
  )
else
  let
    extra = nativeSettings {
      who = "nixlab.app ${name}";
      inherit args;
      container = nixos == null;
      own = common.nativeOwn ++ [
        "image"
        "nixos"
        "state"
        "noBackup"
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
      inherit
        name
        namespace
        node
        port
        host
        image
        nixos
        syncWave
        secretEnv
        ;
      inherit (extra) podmanOptions owner responseHeaders;
      command = args.command or null;
      args = args.args or null;
      stateSizes = state;
      inherit stateOn devices noBackup;
      env = common.envValues env;
      state = lib.attrNames state;
    };
  }
