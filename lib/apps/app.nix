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
assert lib.assertMsg (lib.elem runtime [
  "kubernetes"
  "native"
]) "nixlab.app ${name}: runtime is \"kubernetes\" or \"native\", not \"${runtime}\"";
assert lib.assertMsg (
  runtime == "native" || image != null
) "nixlab.app ${name}: on Kubernetes it needs an image";
assert lib.assertMsg (
  runtime == "kubernetes" || node != null
) "nixlab.app ${name}: native apps need a node";
assert lib.assertMsg (
  runtime == "kubernetes" || image != null || nixos != null
) "nixlab.app ${name}: native apps need an image or a nixos module";
# The login sits in the Kubernetes gateway (Traefik): a native app would
# be published without it.
assert lib.assertMsg (runtime == "kubernetes" || !(args.auth or false))
  "nixlab.app ${name}: auth = true isn't available for native apps yet (the login runs in the Kubernetes gateway): keep the app on Kubernetes, or reach it over the VPN only";
if runtime == "kubernetes" then
  assert lib.assertMsg (
    stateOn == "node"
  ) "nixlab.app ${name}: stateOn = \"nas\" is for native apps (runtime = \"native\")";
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
      own = [
        "name"
        "port"
        "host"
        "namespace"
        "image"
        "nixos"
        "state"
        "env"
        "secretEnv"
        "secrets"
        "runtime"
        "node"
        "stateOn"
        "noBackup"
        "syncWave"
        "exposure"
        "vpnGroups"
        "healthcheck"
      ];
    };
  in
  assert lib.assertMsg (extra.errors == [ ]) (lib.concatStringsSep "\n" extra.errors);
  {
    nixlab.nativeApps.${name} = {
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
      exposure = vars.exposure.of host (args.exposure or null);
      vpnGroups = args.vpnGroups or null;
      stateSizes = state;
      inherit stateOn devices noBackup;
      env = common.envValues env;
      state = lib.attrNames state;
    };
    nixlab.appSecrets = lib.mapAttrs (_: keys: { inherit namespace keys; }) secrets;
    nixlab.healthchecks = lib.optionalAttrs (args ? healthcheck) { ${name} = args.healthcheck; };
  }
