# Every version pinned, read from pins/: what to run in pins/default.nix (the
# decisions: images by tag and digest, Helm charts and releases by version,
# the only file Renovate edits) and what's computed from it in pins/lock.json
# (charts' and releases' hashes, the VM tests' images with theirs: written by
# `nix run .#fix`, never by hand). Like flake.nix and flake.lock.
#
# A homelab repo has the same two files (its pins/), laid over nixlab's: its
# images, charts, releases and icons next to nixlab's, and in their place
# when a name is the same (a platform chart held back).
#
#   images.<name>    "registry/repository:tag@sha256:...", or
#                    { ref; from ? "chart:<chart>" | "test"; byDigest ? true; major ? true; why ? ""; }
#                    from: a chart's own image (it pins what the chart renders,
#                    `nix run .#fix` keeps them), or a VM test's fixture.
#                    byDigest = false: the chart's image (ref: a repository,
#                    any tag) runs by tag, never by digest; why says why.
#                    major = false: a new major version needs more than a tag
#                    bump (a database whose newer major can't read the old
#                    one's files without a migration nothing automated can
#                    run, e.g. PostgreSQL): Renovate never proposes one
#                    (lib/update-units.nix majorPinRules), whatever it
#                    follows; the weekly update tool honours it too.
#   charts.<name>    { repo; chart ? <name after the "/">; version; }, named
#                    "<repo>/<chart>" (modules read charts.<repo>.<chart>)
#   releases.<name>  { version; url = v: "..."; tags; }: a file of a release
#                    (url for a version), its releases the git tags (v<x.y.z>)
#                    of the repository tags names.
#   icons            { repo; commit; names; }: one GitHub repository of app
#                    icons (homarr-labs/dashboard-icons, Apache-2.0), pinned
#                    by commit; each of `names` is svg/<name>.svg there, a
#                    fixed-output fetch of its own (pins/lock.json icons.hashes.<name>),
#                    read by lib/catalog's catalog-site output (meta.icon). Two
#                    mirrors (raw.githubusercontent.com, then jsDelivr's
#                    GitHub CDN; byte-identical at the same commit, so one
#                    hash covers both) and a longer curl retry: an outage or a
#                    503 on one CDN (nixlab-sh/nixlab#527, #536, #560, #572,
#                    #579) shouldn't fail CI for an icon already fetched once.
#

# pins/lock.json's native.<app> is what `nix run .#fix` computes for a
# catalog entry whose native package follows its image (version.follows =
# "image", lib/catalog.nix): the image's version, each source's hashes (src,
# npmDeps, cargoDeps) and, for the one source with nuget = true, its .NET
# dependencies (native.<app>.nuget.<source>). Machine-written, like the rest
# of the lock.
{ lib }:

let
  # pins/default.nix and pins/lock.json of a directory (an empty lock when
  # there's none yet: `nix run .#fix` writes it).
  read =
    dir:
    let
      lockFile = dir + "/lock.json";
    in
    {
      decisions = import (dir + "/default.nix");
      lock = if builtins.pathExists lockFile then builtins.fromJSON (builtins.readFile lockFile) else { };
      where = toString dir;
    };

  stale =
    what: throw "pins/lock.json has no ${what} (or one for another version): run `nix run .#fix`";

  # The last part of "<repo>/<chart>".
  chartName = name: lib.last (lib.splitString "/" name);

  # One layer's pins, resolved against its lock: an image as an attrset, a
  # chart and a release with their hashes (read only when used, so a stale
  # lock fails the render that needs it, with what to run).
  resolve =
    {
      decisions,
      lock,
      ...
    }:
    {
      images = lib.mapAttrs (
        name: i:
        let
          image = {
            byDigest = true;
            from = null;
            major = true;
            why = "";
          }
          // (if builtins.isString i then { ref = i; } else i);
        in
        image
        // {
          # `nix run .#new`'s stub (tools/new.nix), until it's an image.
          ref =
            if lib.hasInfix "TODO" image.ref then
              throw "pins/default.nix: images.${name}: fill in its image, as \"registry/repository:tag@sha256:<digest>\" (crane digest registry/repository:tag gives the digest), then run `nix run .#fix`"
            else
              image.ref;
        }
      ) (decisions.images or { });
      charts = lib.mapAttrs (
        name: c:
        let
          chart = c.chart or (chartName name);
          locked = lock.charts.${name} or { };
        in
        c
        // {
          inherit chart;
          chartHash =
            if (locked.version or null) == c.version && (locked.repo or null) == c.repo then
              locked.hash
            else
              stale "hash for the chart ${name} ${c.version}";
        }
      ) (decisions.charts or { });
      releases = lib.mapAttrs (
        name: r:
        let
          locked = lock.releases.${name} or { };
        in
        r
        // {
          url = r.url r.version;
          hash =
            if (locked.version or null) == r.version then
              locked.hash
            else
              stale "hash for the release ${name} ${r.version}";
        }
      ) (decisions.releases or { });
      # icons.<name>: one file of the pinned icon repository, by commit
      # (decisions.icons = { repo; commit; names; }), each a fixed-output
      # fetch (its own hash, pins/lock.json icons.hashes.<name>), with a
      # second mirror and a longer retry (see the top of this file) so a
      # 503 from one CDN doesn't fail the fetch outright.
      icons =
        let
          i = decisions.icons or { };
          locked = lock.icons or { };
          current = (locked.commit or null) == (i.commit or null);
        in
        lib.genAttrs (i.names or [ ]) (name: {
          urls = [
            "https://raw.githubusercontent.com/${i.repo}/${i.commit}/svg/${name}.svg"
            "https://cdn.jsdelivr.net/gh/${i.repo}@${i.commit}/svg/${name}.svg"
          ];
          curlOptsList = [
            "--retry"
            "5"
            "--retry-delay"
            "3"
          ];
          hash =
            if current then
              locked.hashes.${name} or (stale "hash for icon ${name}")
            else
              stale "hash for icon ${name}";
        });
      vmTests = lock.vmTests or { };
      lockImages = lock.images or { };
      native = lock.native or { };
    };

  nixlabPins = read ../pins;

  # nixlab's pins, and a homelab repo's (its pins/ directory, or null) over
  # them.
  merged =
    userPinsDir:
    let
      base = resolve nixlabPins;
      user = if userPinsDir == null then null else resolve (read userPinsDir);
    in
    if user == null then base else lib.mapAttrs (k: v: v // user.${k}) base;
in
{
  inherit read resolve merged;
  nixlab = resolve nixlabPins;

  # charts.<repo>.<chart>, each a downloaded chart (nixidy's charts option),
  # from resolved charts.
  chartTree =
    helm: charts:
    lib.foldl' lib.recursiveUpdate { } (
      lib.mapAttrsToList (
        name: c:
        let
          parts = lib.splitString "/" name;
        in
        if lib.length parts != 2 then
          throw "pins/default.nix: charts.${name}: name it \"<repo>/<chart>\""
        else
          lib.setAttrByPath parts (
            helm.downloadHelmChart {
              inherit (c) repo chart version;
              inherit (c) chartHash;
            }
          )
      ) charts
    );

  # pins/default.nix in its one layout (the pins check compares, the update
  # tool writes it so): every attribute sorted, one per line, nixfmt's style
  # once nixfmt has run. A release's url is a function of the version: it's
  # written back from what it gives for "@version@".
  format =
    let
      ident = s: builtins.match "[a-zA-Z_][a-zA-Z0-9_'-]*" s != null && !lib.elem s keywords;
      keywords = [
        "if"
        "then"
        "else"
        "assert"
        "with"
        "let"
        "in"
        "rec"
        "inherit"
        "or"
      ];
      esc = lib.replaceStrings [ "\\" "\"" "\${" "\n" ] [ "\\\\" "\\\"" "\\\${" "\\n" ];
      str = s: "\"" + esc s + "\"";
      name = n: if ident n then n else str n;
      sentinel = "@version@";
      urlOf =
        u:
        let
          s = if builtins.isFunction u then u sentinel else u;
        in
        "v: \"" + lib.concatStringsSep "\${v}" (map esc (lib.splitString sentinel s)) + "\"";
      value =
        k: v:
        if k == "url" then
          urlOf v
        else if builtins.isString v then
          str v
        else if builtins.isBool v then
          lib.boolToString v
        else if builtins.isInt v then
          toString v
        else if builtins.isAttrs v then
          attrs v
        else if builtins.isList v then
          "[ " + lib.concatMapStringsSep " " (value k) v + " ]"
        else
          throw "pins/default.nix: ${k}: a string, a boolean, a number, a list or an attribute set";
      attrs =
        a:
        if a == { } then
          "{ }"
        else
          "{\n" + lib.concatMapStrings (k: "${name k} = ${value k a.${k}};\n") (lib.attrNames a) + "}";
    in
    pins:
    ''
      # What's pinned (nixlab's lib/pins.nix says how): images by tag and
      # digest, Helm charts and releases by version. You, Renovate and `nix
      # run .#update` change it; `nix run .#fix` then writes what follows from
      # it (pins/lock.json: the hashes) and this file again in its one layout
      # (sorted, one setting a line). Comments don't stay: say why where a pin
      # is used.
    ''
    + attrs (
      lib.filterAttrs (_: v: v != { }) {
        charts = pins.charts or { };
        icons = pins.icons or { };
        images = pins.images or { };
        releases = pins.releases or { };
      }
    )
    + "\n";
}
