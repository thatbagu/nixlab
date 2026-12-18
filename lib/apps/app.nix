# One app, two ways to run it: on Kubernetes (like nixlab.webApp), or
# natively on a node, as a NixOS service (`nixos`) or a Podman container
# (`image`). Either way it gets a route at `host` with a certificate, a
# DNS name, its Secrets, and its `volumes` kept and backed up. Switching is
# `runtime`: with per-app backups on and a `node`, its data goes along
# (modules/apps/handover/app.nix: the side it leaves hands it over, the side
# it reaches takes it before the app starts).
#   { nixlab, ... }: nixlab.app {
#     name = "jellyfin"; host = "jellyfin.${nixlab.vars.domain}"; port = 8096;
#     image = "docker.io/jellyfin/jellyfin:10.11.0";
#     volumes.config = { size = "5Gi"; native = "/config"; };
#     runtime = "native"; node = "mymaster";
#   }
{
  lib,
  vars,
  common,
  nativeSettings,
  webApp,
  # The runtime switch's platform side (modules/apps/handover/app.nix).
  platformHandover,
}:

{
  name,
  port,
  host ? "${name}.${vars.domain}", # null: no route
  namespace ? name,
  image ? null, # the container: Kubernetes, or Podman natively
  nixos ? null, # native only: a NixOS module running it instead of `image`
  unit ? null, # with nixos: its main systemd service, when not named like the app (lib/native-state.nix unitOf)
  handoverUnits ? [ ], # with nixos: more systemd services to gate behind its takeover, when it can't find them itself (lib/native-state.nix handoverUnitsOf)
  secretFiles ? { }, # native: { <sops-nix name> = { secret; key; }; }: files on its node from its Secrets (a catalog entry's secrets)
  # { config = { size = "5Gi"; native = "/config"; kubernetes ? native;
  # backup ? true; }; }: its data, each volume its path on either side (in
  # the container, or natively on the node with `nixos`), on Kubernetes the
  # claim <name>-<volume>
  volumes ? { },
  # What its data needs that the defaults don't give (as a catalog entry's
  # catalog/handover/<name>.nix): volumes.<volume>.{subPath,owner,exclude},
  # convert, hooks, move = { enable = false; reason; }
  handover ? { },
  env ? { },
  secretEnv ? { }, # { VAR = { secret; key; }; }
  secrets ? { }, # as nixlab.webApp's (made by nix run .#secrets -- sync)
  runtime ? "kubernetes", # or "native"
  node ? null, # native: the node (hostname) it runs on
  stateOn ? "node", # native: "nas" keeps `state` on the NAS (NFS)
  devices ? [ ], # [ "/dev/ttyUSB0" ]: host devices (on `node`)
  syncWave ? 4,
  keepOldData ? true, # switching runtime: keep the side it left's data (false: deleted once handed over)
  fresh ? false, # switching runtime: don't hand its data over (each side starts with what it has)
  # (The catalog's: the node its native side has, on Kubernetes; a chart's
  # names for its claims; who restored data is given to on Kubernetes.)
  handoverNode ? node,
  claims ? { },
  kubeOwner ? null,
  # (Claims its retire Job's hooks mount on Kubernetes, besides its
  # volumes: a chart's own database's, at rest. The catalog's.)
  retireClaims ? [ ],
  # (Its form on Kubernetes: "image", or as the catalog says: "chart",
  # "nixos-image". The switches it makes are native-><it> and back.)
  kubeForm ?
    if (args.labels or { })."nixlab.dev/kind" or null == platformHandover.forms.nixosImage then
      platformHandover.forms.nixosImage
    else
      platformHandover.forms.image,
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
assert lib.assertMsg
  (lib.all (a: !(args ? ${a})) [
    "state"
    "stateMap"
    "noBackup"
  ])
  "nixlab.app ${name}: state, stateMap and noBackup are now volumes: volumes.<volume> = { size = \"5Gi\"; native = \"/config\"; kubernetes = \"/config\"; backup = true; } (name a volume after its old path, \"config\" for \"/config\", and it keeps its claim and backups: docs/app-modules.md)";
assert lib.assertMsg (runtime == "native" || image != null)
  "nixlab.app ${name}: on Kubernetes it needs an image: image = nixlab.images.<name> (pinned in pins/default.nix), or runtime = \"native\" with a nixos module";
assert lib.assertMsg (runtime == "kubernetes" || image != null || nixos != null)
  "nixlab.app ${name}: native apps need an image or a nixos module: set image = nixlab.images.<name> (pinned in pins/default.nix), or nixos = { ... }";
let
  inherit (import ../helpers/names.nix { inherit lib; }) uidOwner;
  h = platformHandover;
  handoverErrors = h.handoverErrors {
    who = "nixlab.app ${name}";
    inherit handover;
    # Yours: native and its image; the catalog's: its entry's (checked
    # there).
    pairs = if args ? kubeForm then h.pairsOf h.kubeForms else h.pairsOf [ kubeForm ];
  };
  # The switch it makes here, and whether it carries the data (a refused
  # one is a build error, unless fresh).
  pair = h.pairOf runtime kubeForm;
  move = h.moveFor handover pair;
  vols = h.volumesOf {
    inherit volumes;
    overrides = handover.volumes or { };
  };
  nativeVols = lib.filter (v: v.native != null) (lib.attrValues vols);
  # Its data between the runtimes (null: not handed over).
  handed = platformHandover.entryOf {
    inherit
      name
      namespace
      runtime
      stateOn
      claims
      keepOldData
      nixos
      image
      ;
    volumes = vols;
    convert = handover.convert or null;
    hooks = handover.hooks or null;
    inherit kubeForm retireClaims;
    fresh = fresh || !twoSided || !move.enable;
    node = handoverNode;
    kubeNode = node;
    owner = args.runAsUser or null;
    kubeOwner =
      if kubeOwner != null then
        kubeOwner
      else if (args.runAsUser or null) != null then
        uidOwner args.runAsUser
      else if (args.labels or { })."nixlab.dev/kind" or null == "nixos-image" then
        "systemd"
      else
        "";
  };
  # The volumes the handover makes the claims of (the rest: webApp).
  handedNames = if handed == null then [ ] else map (p: p.volume) handed.paths;
  handoverArgs = [
    "keepOldData"
    "fresh"
    "handoverNode"
    "twoSided"
    "volumes"
    "handover"
    "claims"
    "kubeOwner"
    "kubeForm"
    "retireClaims"
  ];
in
assert lib.assertMsg (handoverErrors == [ ]) (lib.concatStringsSep "\n" handoverErrors);
assert lib.assertMsg (!twoSided || move.enable || fresh)
  "nixlab.app ${name}: its data can't be carried by the switch ${pair} (${
    if move.reason != null then move.reason else "its handover says so: move.enable = false"
  }). If it starts afresh here, set fresh = true (its data on the other side stays where it is)";
if runtime == "kubernetes" then
  assert lib.assertMsg (!(args ? storage))
    "nixlab.app ${name}: its data is volumes (volumes.data = { size = \"1Gi\"; native = \"/data\"; }), not storage";
  lib.recursiveUpdate (webApp (
    removeAttrs args (
      [
        "runtime"
        "nixos"
        "unit"
        "handoverUnits"
        "secretFiles"
        "stateOn"
      ]
      ++ handoverArgs
    )
    // {
      inherit image node devices;
      # Its volumes at their paths on Kubernetes (a subPath's directory
      # mounted there; none of those native only); the claims of those
      # handed over are the handover's.
      volumes = lib.mapAttrs (v: x: {
        inherit (x) size backup;
        path = x.kubernetes;
        subPath = x.subPath.kubernetes;
        claim = claims.${v} or (h.claimOf name v);
        create = !(lib.elem v handedNames);
      }) (lib.filterAttrs (_: h.onKube) vols);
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
          "handoverUnits"
          "secretFiles"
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
        handoverUnits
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
      inherit stateOn devices;
      env = common.envValues env;
      # Its volumes' native paths, those left out of backups, and each
      # one's repository (both runtimes': modules/apps/handover repoOf).
      state = map (v: v.native) nativeVols;
      noBackup = map (v: v.native) (lib.filter (v: !v.backup) nativeVols);
      repos = lib.listToAttrs (
        map (
          v:
          lib.nameValuePair v.native (
            h.repoOf {
              inherit namespace name;
              volume = v.name;
            }
          )
        ) nativeVols
      );
    };
  }) { nixlab.handovers = lib.optionalAttrs (handed != null) { ${name} = handed; }; }
