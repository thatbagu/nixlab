# Updates come one per app: everything a definition pins (its chart, the
# chart's own images, its images, its releases) is one update, and a pin
# nobody owns (or several share) is one on its own. The update tool
# (tools/update.sh) and Renovate (the groups `nix run .#fix` writes into
# renovate.json5) both group by this, so they make the same updates.
#
# index: "<kind>/<name>" -> { pins = { images; charts; releases; }; ... }
# (lib/pin-owners.nix until lib.testIndex has the same field).
{ lib }:

let
  sections = [
    "images"
    "charts"
    "releases"
  ];

  # A pin's owner, where exactly one definition owns it:
  # { images.<name> = "<kind>/<name>"; charts...; releases...; }.
  ownerOf =
    index:
    lib.genAttrs sections (
      section:
      let
        claims = lib.concatLists (
          lib.mapAttrsToList (def: d: map (pin: { inherit def pin; }) (d.pins.${section} or [ ])) index
        );
        byPin = builtins.groupBy (c: c.pin) claims;
      in
      lib.mapAttrs (_: cs: (lib.head cs).def) (
        lib.filterAttrs (_: cs: lib.length (lib.unique (map (c: c.def) cs)) == 1) byPin
      )
    );

  # What Renovate calls a pin (renovate/default.json5's regex manager):
  # an image's registry/repository (an image with a digest: Renovate reads
  # only those), a chart's name.
  imageDep =
    ref:
    let
      base = lib.head (lib.splitString "@" ref);
      parts = lib.splitString "/" base;
      last = lib.last parts;
      repo = lib.head (lib.splitString ":" last);
    in
    lib.concatStringsSep "/" (lib.init parts ++ [ repo ]);
  refOf = i: if builtins.isString i then i else i.ref or "";
  chartDep = name: c: c.chart or (lib.last (lib.splitString "/" name));

  # Renovate's packageRules for one update per app: a definition's pins in
  # one group ("<kind>/<name>"), its images' new tags in another (they
  # wait for you, as the update tool's version:<definition> does), and
  # every major version on its own (Renovate splits majors out of a group:
  # the update tool's major:<definition>). Only pins Renovate reads.
  renovateRules =
    { decisions, index }:
    let
      owners = ownerOf index;
      images = lib.filterAttrs (
        n: i: owners.images ? ${n} && lib.hasInfix "@sha256:" (refOf i) && !lib.hasInfix "TODO" (refOf i)
      ) (decisions.images or { });
      charts = lib.filterAttrs (n: _: owners.charts ? ${n}) (decisions.charts or { });
      rulesOf =
        def:
        let
          own = section: lib.filterAttrs (_: d: d == def) owners.${section};
          imageDeps = lib.unique (
            lib.sort lib.lessThan (
              lib.mapAttrsToList (_: i: imageDep (refOf i)) (lib.intersectAttrs (own "images") images)
            )
          );
          chartDeps = lib.unique (
            lib.sort lib.lessThan (lib.mapAttrsToList chartDep (lib.intersectAttrs (own "charts") charts))
          );
          slug = lib.replaceStrings [ "/" ] [ "-" ] def;
        in
        lib.optional (imageDeps ++ chartDeps != [ ]) {
          groupName = def;
          groupSlug = slug;
          matchDepNames = lib.unique (lib.sort lib.lessThan (imageDeps ++ chartDeps));
        }
        ++ lib.optional (imageDeps != [ ]) {
          groupName = "${def} new versions";
          groupSlug = "${slug}-new-versions";
          matchDatasources = [ "docker" ];
          matchDepNames = imageDeps;
          matchUpdateTypes = [
            "minor"
            "patch"
          ];
        };
    in
    lib.concatMap rulesOf (lib.attrNames index);

  # The lines renovate.json5 has between the markers (in its packageRules),
  # in its style: JSON5, one rule a block, indented four spaces.
  markers = {
    begin = "// BEGIN nixlab update groups: written by `nix run .#fix` (one update per app); don't edit";
    end = "// END nixlab update groups";
  };
  renovateBlock =
    rules:
    let
      key =
        k: v:
        "      ${k}: ${
                if builtins.isList v then
                  "[" + lib.concatMapStringsSep ", " builtins.toJSON v + "]"
                else
                  builtins.toJSON v
              },";
      order = [
        "groupName"
        "groupSlug"
        "matchDatasources"
        "matchDepNames"
        "matchUpdateTypes"
      ];
      rule =
        r:
        "    {\n"
        + lib.concatMapStrings (k: lib.optionalString (r ? ${k}) (key k r.${k} + "\n")) order
        + "    },\n";
    in
    lib.concatMapStrings rule rules;

  # renovate.json5's text with its block (between the markers) as given;
  # null when it has no markers.
  withBlock =
    text: block:
    let
      lines = lib.splitString "\n" text;
      trimmed = l: lib.trim l;
      at = m: lib.lists.findFirstIndex (l: trimmed l == m) null lines;
      b = at markers.begin;
      e = at markers.end;
    in
    if b == null || e == null || e < b then
      null
    else
      lib.concatStringsSep "\n" (
        lib.take (b + 1) lines
        ++ lib.optional (block != "") (lib.removeSuffix "\n" block)
        ++ lib.drop e lines
      );
in
{
  inherit
    ownerOf
    imageDep
    renovateRules
    renovateBlock
    markers
    withBlock
    ;
}
