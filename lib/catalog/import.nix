# The catalog's import contract (docs/catalog-entries-writing.md, "The
# import section"): what an outside install (a Docker Compose volume, a
# plain folder, ...) already looks like, so an importer (M2: no CLI yet,
# only this contract) can recognize it and know where its data goes. Mostly
# derived from an entry's own data (its pinned image, its volumes' own
# paths, its version, meta.dbRestore); an entry declares only what isn't:
#   import.alternatives  popular images besides the one nixlab pins
#                        (linuxserver.io, hotio, ...), researched per app,
#                        only real, maintained ones: [ "<repo>" ... ] (no
#                        tag: recognition matches the repository, any tag).
#   import.paths.<ref>   where an alternative's own image lays a volume out,
#                        only for a volume whose path there differs from
#                        the default mapping (every recognized image's: the
#                        volume's own `kubernetes` path, null for one left
#                        out of the mapping entirely, e.g. a cache with no
#                        path in that image at all).
#   import.database      "sqlite" (a plain file in the volume, carried with
#                        it, needing no load step of its own) or "postgres"
#                        (a server database: also needs meta.dbRestore, its
#                        existing load path, with a dumpFile (the exact name
#                        it loads from: --db-dump is copied there, whatever
#                        the given file was itself called) - importErrors
#                        checks both); left out: no database (its data is
#                        files only).
#   import.after          a hook, same shape as a handover hook
#                        (modules/apps/handover's hooksOn: a string, or
#                        { native; kubernetes; }), run once imported data is
#                        in place and the app has started (e.g. Nextcloud's
#                        occ files:scan).
#   import.versionCommand shell, run in the source data's own directory,
#                        printing its version (for comparing against
#                        nixlab's own, M2): optional.
# lib/catalog/catalog.nix's importOf/importErrors call this per entry, with
# its already-derived version (versionOf) and volumes (volumesOf).
{ lib }:

rec {
  keys = [
    "alternatives"
    "paths"
    "database"
    "after"
    "versionCommand"
  ];
  databaseEngines = [
    "sqlite"
    "postgres"
  ];

  # An image ref's repository (no tag, no digest): recognition matches it,
  # whatever tag or digest the source has, the same as a declared
  # alternative (above: "<repo>", no tag).
  repoOf = ref: lib.head (lib.splitString ":" (lib.head (lib.splitString "@" ref)));

  # The entry's own pinned image (version.image, through `images`, pins/
  # default.nix), its repository alone: what it already recognizes before
  # any alternative is declared. [] for an entry with no version (e.g. a
  # Kubernetes-only module: nothing of its own to recognize).
  pinnedImages =
    { version, images }:
    lib.optional (version != null && images ? ${version.image}) (repoOf images.${version.image});

  # The default path mapping: each volume's own Kubernetes-side path
  # (volumesOf already defaults it to the native one when an entry has no
  # Kubernetes side of its own); null (one-sided, e.g. a local database
  # kept out of a chart's own volumes) left out: not part of any image's
  # layout to recognize.
  defaultPaths =
    volumes: lib.filterAttrs (_: p: p != null) (lib.mapAttrs (_: v: v.kubernetes) volumes);

  # An entry's import contract: recognition (the images it already pins,
  # then its declared alternatives, each with its own path mapping),
  # database (null, or its engine and its existing load path) and after.
  importOf =
    {
      entry,
      images,
      version,
      volumes,
    }:
    let
      raw = entry.import or { };
      pinned = pinnedImages { inherit version images; };
      alternatives = raw.alternatives or [ ];
      recognized = pinned ++ alternatives;
      base = defaultPaths volumes;
      pathsOf = ref: lib.filterAttrs (_: p: p != null) (base // (raw.paths.${ref} or { }));
      engine = raw.database or null;
    in
    {
      images = map (ref: {
        inherit ref;
        paths = pathsOf ref;
      }) recognized;
      database =
        if engine == null then
          null
        else
          {
            inherit engine;
            loadPath = entry.meta.dbRestore or null;
          };
      version = {
        pinned = version;
        command = raw.versionCommand or null;
      };
      after = raw.after or null;
    };

  # What's wrong with an entry's own `import` (docs/catalog-entries-writing.md,
  # "The import section"): unknown keys, a path given for an image that
  # isn't recognized (not the entry's own pin, nor declared in
  # `alternatives`), an unknown database engine, or "postgres" with no load
  # path (meta.dbRestore): "sqlite" is a plain file, carried with its
  # volume; a server database needs one.
  importErrors =
    {
      name,
      entry,
      version,
      images,
    }:
    let
      raw = entry.import or { };
      where = "catalog entry ${name}: import";
      unknown = map (k: "${where}.${k} isn't one of its settings (${lib.concatStringsSep ", " keys})") (
        lib.attrNames (removeAttrs raw keys)
      );
      recognized = pinnedImages { inherit version images; } ++ (raw.alternatives or [ ]);
      pathRefs = lib.attrNames (raw.paths or { });
      engine = raw.database or null;
    in
    unknown
    ++ map (
      ref:
      "${where}.paths.${ref} is given, but import.alternatives doesn't name it (nor is it its own pinned image)"
    ) (lib.subtractLists recognized pathRefs)
    ++ lib.optional (
      engine != null && !lib.elem engine databaseEngines
    ) "${where}.database is \"sqlite\" or \"postgres\", not ${builtins.toJSON engine}"
    ++
      lib.optional (engine == "postgres" && (entry.meta.dbRestore or null) == null)
        "${where}.database = \"postgres\" needs meta.dbRestore (its existing load path): docs/catalog-entries-writing.md"
    ++
      lib.optional
        (
          engine == "postgres"
          && (entry.meta.dbRestore or null) != null
          && !(builtins.isString (entry.meta.dbRestore.dumpFile or null))
        )
        "${where}.database = \"postgres\" needs meta.dbRestore.dumpFile (the exact file name its load path expects, for nixlab import data to copy --db-dump to): docs/catalog-entries-writing.md";
}
