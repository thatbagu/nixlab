# The app catalog's machinery (the apps are data: catalog/<name>.nix, and
# yours: mkFlake's extraCatalog): where an app can and will run, its typed
# settings, its NixOS module (the catalog's settings with yours over them),
# and its image's name and tag on Kubernetes for an entry without a
# Kubernetes side of its own, when you allow it (a NixOS image: that module
# booted under systemd, oci.nix, built on each node; the render computes the
# same tag from the same inputs, so there's no registry).
{
  lib,
  oci,
  priorities,
  # Your entries (mkFlake's extraCatalog): a directory of <name>.nix, or an
  # attrset of entries; each wins over nixlab's of the same name.
  extraCatalog ? null,
}:

rec {
  inherit (oci) image repository;

  # Entries from a directory (each <name>.nix, or <name>/default.nix; names
  # starting with "_" are skipped, like apps/), or an attrset of entries
  # (each a set, a file, or a function of { lib }, as nixlab's).
  load =
    src:
    let
      fromDir = lib.mapAttrs' (n: t: lib.nameValuePair (lib.removeSuffix ".nix" n) (src + "/${n}")) (
        lib.filterAttrs (
          n: t:
          !lib.hasPrefix "_" n
          && n != "default.nix"
          && (
            (t == "regular" && lib.hasSuffix ".nix" n)
            || (t == "directory" && builtins.pathExists (src + "/${n}/default.nix"))
          )
        ) (builtins.readDir src)
      );
      raw = if builtins.isAttrs src && !(src ? outPath) then src else fromDir;
      entry =
        e:
        let
          v = if builtins.isPath e || builtins.isString e then import e else e;
        in
        if lib.isFunction v then v { inherit lib; } else v;
    in
    if src == null then
      { }
    else
      lib.mapAttrs (_: e: {
        value = entry e;
        # Where it's written, when it's a file or a directory of its own
        # (the image's tag hashes it: tagOf).
        source = if builtins.isPath e || builtins.isString e then e else null;
      }) raw;

  nixlabEntries = import ../catalog { inherit lib; };
  loaded = load extraCatalog;
  # The entries, by name: nixlab's (catalog/), yours over them.
  entries = nixlabEntries // lib.mapAttrs (_: e: e.value) loaded;
  # Each entry's source: nixlab's own file, or yours (a file, or a directory
  # with everything in it); null for an entry given inline (an attrset).
  sources =
    lib.mapAttrs (n: _: ../catalog + "/${n}.nix") nixlabEntries // lib.mapAttrs (_: e: e.source) loaded;

  # An app's settings with its entry's own typed (its `settings`, module
  # options: nixlab's features for it, the same on both sides, e.g. Forgejo's
  # mirrors) and their defaults filled in: what its native and Kubernetes
  # sides get as `app`. (vars.nix types them already; this also covers the
  # tools and tests, which read vars.nix as it is.)
  withSettings =
    name: app:
    let
      opts = entries.${name}.settings or { };
      own = lib.filterAttrs (n: v: opts ? ${n} && v != null) app;
    in
    # (An app that has them all already went through here: settingsOf's.)
    if lib.all (n: (app.${n} or null) != null) (lib.attrNames opts) then
      app
    else
      app
      //
        removeAttrs
          (lib.evalModules {
            prefix = [
              "apps"
              name
            ];
            modules = [
              { options = opts; }
              {
                _file = "vars.nix";
                config = own;
              }
            ];
          }).config
          [ "_module" ];

  # What an entry's Kubernetes side is: "chart" (its Helm chart, through
  # nixlab.chartApp), "image" (its image, through nixlab.webApp),
  # "nixos-image" (none: its NixOS configuration as an image, oci.nix, when
  # you allow it: apps.<name>.nixosImage) or "module" (a nixidy module the
  # platform routes).
  # (Once per entry: kinds.)
  kindOf = name: kinds.${name};
  kinds = lib.mapAttrs (
    name: e:
    if e ? kubernetes then
      if
        (e.kubernetes (
          withSettings name {
            host = "${name}.example.org";
            node = null;
            runtime = "kubernetes";
            proxies = [ ];
          }
        )) ? chart
      then
        "chart"
      else
        "image"
    else if e ? native then
      "nixos-image"
    else
      "module"
  ) entries;

  # How an entry can run: meta.runtimes when it says, else from its form (a
  # NixOS module: natively; on Kubernetes, its own side, else as a NixOS
  # image, which you allow per app). The tests check every entry claiming
  # "kubernetes" works.
  runtimesOf =
    e:
    e.meta.runtimes
      or (lib.optional (e ? native) "native" ++ lib.optional (e ? native || e ? kubernetes) "kubernetes");

  # The runtime an app gets: the one asked for (apps.<name>.runtime), else
  # Kubernetes when the lab runs k3s and the app can, else natively when it
  # can (a native-only app runs natively next to k3s).
  runtimeFor =
    {
      can,
      asked ? null,
      kube,
    }:
    if asked != null then
      asked
    else if kube && lib.elem "kubernetes" can then
      "kubernetes"
    else if lib.elem "native" can then
      "native"
    else
      "kubernetes";

  # An app's NixOS module: the catalog's settings, yours (apps.<name>.native)
  # over them: natively, and on Kubernetes in its NixOS image.
  # native.extra (optional): a NixOS module of the app's own (e.g. a helper
  # unit needing pkgs or config), imported as it is: only the settings in
  # native.nixos are the catalog's defaults under yours.
  nixosOf =
    name: app:
    let
      a = withSettings name app;
    in
    {
      imports = [
        (priorities.deepDefault (entries.${name}.native.nixos a))
        ((entries.${name}.native.extra or (_: { })) a)
        (app.native or { })
      ];
    };

  # Its NixOS image's configuration (oci.nix adds what booting in a pod
  # needs): its NixOS module, and with single sign-on through the internal
  # CA, the bundle trusting Dex's certificate for every unit (a unit doesn't
  # get the container's environment, which has SSL_CERT_FILE too).
  imageNixosOf =
    name: app:
    let
      caFile = app.sso.caFile or null;
    in
    {
      imports = [ (nixosOf name app) ];
      systemd.globalEnvironment = lib.optionalAttrs (caFile != null) {
        SSL_CERT_FILE = caFile;
        NIX_SSL_CERT_FILE = caFile;
      };
    };

  # What each kind is called where it's shown (the catalog page, nixlab
  # status and routes).
  kindLabels = {
    chart = "chart";
    image = "image";
    nixos-image = "NixOS image";
    module = "module";
  };

  # Its state paths and their sizes (native.state, or a function of the
  # app's settings: a size it lets you change); none without a NixOS form
  # (an image entry's own `state` says them) or without state.
  stateOf =
    name: app:
    let
      s = entries.${name}.native.state or { };
    in
    if lib.isFunction s then s (withSettings name app) else s;

  # Where each native state path is on Kubernetes (stateMap: the same path
  # when it doesn't say).
  stateMapOf =
    name: app:
    let
      e = entries.${name};
    in
    lib.genAttrs (lib.attrNames (stateOf name app)) (p: e.stateMap.${p} or p);

  # The image's name and tag, from what decides its contents: the app's
  # settings, its catalog entry, the image's builder and nixpkgs (not the
  # build's output path: the render and the nodes evaluate it with different
  # pkgs instances).
  tagOf =
    {
      name,
      settings,
      nixpkgs,
    }:
    builtins.substring 0 16 (
      builtins.hashString "sha256" (
        builtins.toJSON {
          inherit name nixpkgs;
          # (Where it runs, who reaches it and the overrides of a Kubernetes
          # side it doesn't have don't change the image. Your NixOS
          # overrides are hashed under their name before apps.<name>.native,
          # so images keep their tags.)
          settings =
            removeAttrs settings [
              "node"
              "exposure"
              "vpnGroups"
              "kubernetes"
              "native"
            ]
            // lib.optionalAttrs (settings ? native) { nixos = settings.native; };
          # The entry's source: its file, or its directory, every file in it
          # (an entry in catalog/<name>/ may import helpers next to it). An
          # entry given inline: the file it's written in (files it imports
          # aren't seen: give it a file or directory of its own for that).
          entry =
            let
              src = sources.${name} or null;
              pos = builtins.unsafeGetAttrPos "native" entries.${name};
            in
            if src != null then
              hashSource src
            else if pos == null then
              ""
            else
              builtins.hashFile "sha256" pos.file;
          builder = builtins.hashFile "sha256" ./oci.nix;
        }
      )
    );

  # A file's hash (the same as hashFile's, so a one-file entry's tag doesn't
  # change), or a directory's: its files' names and hashes.
  hashSource =
    p:
    if builtins.readFileType p == "directory" then
      builtins.hashString "sha256" (
        builtins.toJSON (lib.mapAttrs (n: _: hashSource (p + "/${n}")) (builtins.readDir p))
      )
    else
      builtins.hashFile "sha256" p;
}
