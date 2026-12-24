# Which definition owns which pin: "<kind>/<name>" -> { pins = { images;
# charts; releases; }; }, each a list of names in pins/default.nix. The
# update tool groups updates by it (one per app: tools/update.sh), and the
# same data writes Renovate's groups (lib/update-units.nix).
#
# PROVISIONAL: lib.testIndex (tests from definitions) will have the same
# `pins` field on each of its definitions. Once it does, lib/update-units.nix
# and the update tool read that instead, and this file is deleted. Keep its
# shape the same until then.
#
# Derived where it can be, without evaluating a lab or a render (only
# pins/default.nix and the catalog entries' text are read):
#   catalog/<name>   the images (images.<name>) and the chart (chart =
#                    "<repo>/<chart>") its entry names, nixlab's and yours
#   platform/<name>  the charts and images below (a module doesn't say which
#                    service it is)
# and every definition that owns a chart owns the chart's own images (from =
# "chart:<chart>"). Only pins that exist count. A pin nobody owns, or that
# several definitions share, is updated on its own.
{ lib }:

let
  # The platform's services and what they pin (a chart's own images follow
  # it). Shared, so on their own: alpine (the VPN's and the catalog's
  # helpers), caddy (the CA page and the VPN's), oauth2-proxy (apps' and the
  # platform UIs' sign-in), postgres (every app's database), gluetun (apps'
  # VPN egress).
  platform = {
    app-backups = {
      charts = [
        "backube/volsync"
        "piraeus/snapshot-controller"
      ];
      images = [ "volsync" ];
    };
    adguard.images = [
      "adguardhome"
      "htpasswd"
    ];
    argocd = {
      charts = [ "argoproj/argo-cd" ];
      images = [ "ksops" ];
    };
    backups.images = [ "rclone" ];
    blocky.images = [ "blocky" ];
    cert-manager.charts = [ "jetstack/cert-manager" ];
    # nixlab.database (lib/apps/database.nix): every app's PostgreSQL, so
    # shared with any catalog entry naming it too (Nextcloud's handover
    # hooks): on its own.
    database.images = [ "postgres" ];
    cilium.charts = [ "cilium/cilium" ];
    ddns.images = [ "curl-jq" ];
    edge.images = [ "haproxy" ];
    externaldns.charts = [ "external-dns/external-dns" ];
    flux.charts = [ "fluxcd-community/flux2" ];
    gateway = {
      charts = [ "traefik/traefik" ];
      images = [ "traefik" ];
      releases = [ "gateway-api" ];
    };
    longhorn.charts = [ "longhorn/longhorn" ];
    metallb.charts = [ "metallb/metallb" ];
    monitoring.charts = [
      "prometheus-community/kube-prometheus-stack"
      "prometheus-community/prometheus"
    ];
    pihole = {
      charts = [ "mojo2600/pihole" ];
      images = [ "pihole" ];
    };
    sso.images = [ "dex" ];
    status-page.images = [ "gatus" ];
    technitium.images = [ "technitium-dns-server" ];
    vpn.images = [ "wireguard" ];
  };

  # A catalog directory's entries (<name>.nix, <name>/default.nix; not
  # default.nix or _*), or an attrset of entries: name -> its file (null:
  # an entry given as a value, nothing to read).
  entryFiles =
    src:
    if builtins.isAttrs src && !(src ? outPath) then
      lib.mapAttrs (_: e: if builtins.isPath e || builtins.isString e then e else null) src
    else
      lib.mapAttrs' (n: _: lib.nameValuePair (lib.removeSuffix ".nix" n) (src + "/${n}")) (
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
  textOf =
    file:
    if file == null then
      ""
    else if lib.pathIsDirectory file then
      builtins.readFile (file + "/default.nix")
    else
      builtins.readFile file;
  # Every capture of a regex in a text.
  matches =
    re: text:
    lib.concatMap (m: if builtins.isList m then lib.filter (x: x != null) m else [ ]) (
      builtins.split re text
    );
  # Which definition alone owns an image (lib/update-units.nix's own
  # ownerOf, for images only: this file is bundled as source text into the
  # update tool on its own, tools/ops/update.nix, so it can't `import
  # ./update-units.nix` to reuse it there, and duplicates the little it
  # needs instead). `followers` below only ever claims an image a
  # following entry alone pins: one a shared service also names, Nextcloud
  # naming the platform's own postgres among its volumes, stays nobody's
  # to follow.
  imageOwner =
    index:
    let
      claims = lib.concatLists (
        lib.mapAttrsToList (def: d: map (pin: { inherit def pin; }) (d.pins.images or [ ])) index
      );
      byPin = builtins.groupBy (c: c.pin) claims;
    in
    lib.mapAttrs (_: cs: (lib.head cs).def) (
      lib.filterAttrs (_: cs: lib.length (lib.unique (map (c: c.def) cs)) == 1) byPin
    );
in
rec {
  inherit platform;

  # The images that follow an entry's version.follows (the default for an
  # entry with a version, "nixpkgs"; lib/catalog.nix): `nix run .#fix` moves
  # the main one's tag with it, Renovate mustn't bump any of them
  # (lib/update-units.nix followRules). Every image the entry pins, not only
  # the one named like it (version.image): a companion image released
  # alongside it (catalog/immich.nix's immich-machine-learning, its
  # immich-postgres) follows the same way, read the same way `definitions`
  # does (every "images.<name>" its own text names), so a new companion
  # image needs no edit here either. The entries are evaluated (called with
  # lib and the pinned images, as the catalog calls them), only as far as
  # their `version`.
  followers =
    {
      decisions,
      catalogDirs,
      # Which side they follow: "nixpkgs" (the images Renovate mustn't bump)
      # or "image" (those whose new versions merge by themselves).
      follows ? "nixpkgs",
    }:
    let
      images = lib.mapAttrs (_: i: if builtins.isString i then i else i.ref or "") (
        decisions.images or { }
      );
      given = { inherit lib images; };
      valuesOf =
        src:
        if builtins.isAttrs src && !(src ? outPath) then
          src
        else
          lib.filterAttrs (_: f: f != null) (entryFiles src);
      call =
        e:
        let
          v = if builtins.isPath e || builtins.isString e then import e else e;
          wanted = lib.functionArgs v;
        in
        if lib.isFunction v then
          v (if wanted == { } then given else builtins.intersectAttrs wanted given)
        else
          v;
      catalog = lib.foldl' (acc: dir: acc // valuesOf dir) { } catalogDirs;
      owners = imageOwner (definitions {
        inherit decisions catalogDirs;
      });
      followingDefs = map (name: "catalog/${name}") (
        lib.filter (
          name:
          let
            v = (call catalog.${name}).version or null;
          in
          builtins.isAttrs v && (v.follows or "nixpkgs") == follows
        ) (lib.attrNames catalog)
      );
    in
    lib.attrNames (lib.filterAttrs (_: def: lib.elem def followingDefs) owners);

  # decisions: pins/default.nix (evaluated); catalogDirs: catalog
  # directories (or attrsets of entries), later ones winning by name:
  # nixlab's catalog/ first, given by the caller.
  definitions =
    {
      decisions,
      catalogDirs,
    }:
    let
      have = section: lib.attrNames (decisions.${section} or { });
      keep = section: names: lib.filter (n: lib.elem n (have section)) (lib.unique names);
      chartImages =
        charts:
        lib.attrNames (
          lib.filterAttrs (
            _: i: builtins.isAttrs i && lib.elem (lib.removePrefix "chart:" (i.from or "")) charts
          ) (decisions.images or { })
        );
      withChartImages =
        p:
        let
          charts = keep "charts" (p.charts or [ ]);
        in
        {
          inherit charts;
          images = keep "images" ((p.images or [ ]) ++ chartImages charts);
          releases = keep "releases" (p.releases or [ ]);
        };
      catalog = lib.foldl' (acc: dir: acc // entryFiles dir) { } catalogDirs;
      fromCatalog = lib.mapAttrs' (
        name: file:
        let
          text = textOf file;
        in
        lib.nameValuePair "catalog/${name}" {
          images = matches ''images\."?([A-Za-z0-9_-]+)'' text;
          charts = matches ''chart = "([^"]+/[^"]+)"'' text;
        }
      ) catalog;
      fromPlatform = lib.mapAttrs' (name: p: lib.nameValuePair "platform/${name}" p) platform;
      all = lib.mapAttrs (_: p: { pins = withChartImages p; }) (fromPlatform // fromCatalog);
    in
    lib.filterAttrs (_: d: d.pins.images ++ d.pins.charts ++ d.pins.releases != [ ]) all;
}
