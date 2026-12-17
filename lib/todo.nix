# What a skeleton from `nix run .#new` (tools/dev/new.nix) leaves to decide: in
# a file it wrote, one comment line per decision,
#   # TODO(new): <field>: <what to decide>
# Until every one is gone the build refuses the file, naming each field: the
# catalog's loader (lib/catalog.nix) an entry, the render
# (modules/k8s/nixidy.nix, found by lib/build/unfinished.nix) a platform
# service and its switch. The
# `unfinished` check (tests/unit/scaffold.nix) finds any left anywhere.
{ lib }:

rec {
  marker = "TODO(new)";

  # Whether a text has the marker. (Not lib.hasInfix: its regular
  # expression, ".*<it>.*", overflows the regex engine's stack on a long
  # text, as the CHANGELOG.)
  hasMarker = text: builtins.length (builtins.split (lib.escapeRegex marker) text) > 1;

  # The fields a file (or a directory's default.nix) still leaves to decide.
  fieldsIn =
    path:
    let
      file = if builtins.readFileType path == "directory" then path + "/default.nix" else path;
      text = builtins.readFile file;
      # "# TODO(new): <field>: ..." -> [ "<field>" ], any other line with
      # the marker -> [ ]. (Only those lines: a regular expression over a
      # long one, as lib.trim's, overflows the regex engine's stack.)
      field =
        l:
        let
          comment = lib.trim l;
          rest = lib.trim (lib.removePrefix "#" comment);
        in
        lib.optional (lib.hasPrefix "#" comment && lib.hasPrefix "${marker}:" rest) (
          lib.trim (lib.head (lib.splitString ":" (lib.removePrefix "${marker}:" rest)))
        );
    in
    # (Most files have none: only those with the marker are split.)
    lib.optionals (hasMarker text) (
      lib.concatMap field (lib.filter hasMarker (lib.splitString "\n" text))
    );

  # What the build says about a file with fields left (shown: its path as
  # the author knows it; doc: the page that says what each field is).
  message =
    {
      shown,
      fields,
      doc,
    }:
    "${shown}: fill in ${lib.concatStringsSep ", " (lib.unique fields)} (see ${doc}); each is a `# ${marker}:` line there, delete it once decided";

  # Every .nix file of paths (files, or directories, recursively) that
  # leaves something to decide, as one message per file (root: what the
  # paths are shown relative to); [ ] when none does.
  unfinished =
    {
      root,
      paths,
      doc,
    }:
    lib.concatMap
      (
        file:
        let
          fields = fieldsIn file;
        in
        lib.optional (fields != [ ]) (message {
          shown = lib.removePrefix (toString root + "/") (toString file);
          inherit fields doc;
        })
      )
      (
        lib.concatMap (
          p:
          if builtins.readFileType p == "directory" then
            lib.filter (f: lib.hasSuffix ".nix" (toString f)) (lib.filesystem.listFilesRecursive p)
          else
            [ p ]
        ) paths
      );
}
