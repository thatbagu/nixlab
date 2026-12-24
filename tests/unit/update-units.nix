# One update per app: who owns which pin (lib/pin-owners.nix) groups the
# update tool's updates and Renovate's pull requests alike
# (lib/update-units.nix). Renovate's groups in renovate.json5 (nixlab's and
# the template's) are what `nix run .#fix` writes from the pins
# (renovate-groups), and the groups follow the ownership (update-units).
# Only pins/default.nix and the catalog entries' text are read: no lab, no
# render.
{
  pkgs,
  lib,
  expect,
  is,
}:

let
  pinOwners = import ../../lib/pin-owners.nix { inherit lib; };
  units = import ../../lib/update-units.nix { inherit lib; };
  fix = "run `nix run .#fix`";

  # The images of every catalog entry that says version.follows = follows:
  # which entries follow is read through the catalog's own machinery
  # (lib/catalog/catalog.nix versionOf, a different implementation than
  # pinOwners.followers below, which reads the entries' text without
  # loading their NixOS modules). An image's sole owner (nixlabOwners,
  # below: one a shared service also names, like Nextcloud naming the
  # platform's own postgres, is nobody's) says which images are a given
  # entry's alone to follow, not only the one named like it: what
  # pinOwners.followers ought to find for nixlab's own catalog, so a new
  # entry's version.follows (or a new companion image) needs no edit here.
  nixlabDeps = import ../nixlab-deps.nix { inherit lib; };
  nixlabCatalog =
    (import ../../lib {
      inherit lib;
      inherit (nixlabDeps) handover interfaces;
    }).catalog;
  followersOf =
    follows:
    lib.sort lib.lessThan (
      lib.attrNames (
        lib.filterAttrs (
          _: def:
          let
            v =
              if lib.hasPrefix "catalog/" def then
                nixlabCatalog.versionOf (lib.removePrefix "catalog/" def)
              else
                null;
          in
          v != null && v.follows == follows
        ) nixlabOwners.images
      )
    );

  # A repository's renovate.json5 against what fix writes there.
  groupsProblem =
    {
      config,
      decisions,
      catalogDirs,
    }:
    let
      index = pinOwners.definitions { inherit decisions catalogDirs; };
      text = builtins.readFile config;
      expected = units.withBlock text (
        units.renovateBlock (
          units.renovateRules { inherit decisions index; }
          ++ units.followRules {
            inherit decisions;
            followers = pinOwners.followers { inherit decisions catalogDirs; };
            imageFollowers = pinOwners.followers {
              inherit decisions catalogDirs;
              follows = "image";
            };
          }
          ++ units.digestRules
        )
      );
    in
    if expected == null then
      "${baseNameOf (toString config)} has no update groups (the lines `${units.markers.begin}` and `${units.markers.end}` in its packageRules): ${fix}"
    else if expected != text then
      "its update groups are out of date: ${fix}"
    else
      null;

  nixlab = {
    decisions = import ../../pins/default.nix;
    catalogDirs = [ ../../catalog ];
  };
  nixlabIndex = pinOwners.definitions nixlab;
  nixlabOwners = units.ownerOf nixlabIndex;
  nixlabRules = units.renovateRules {
    inherit (nixlab) decisions;
    index = nixlabIndex;
  };

  # A made-up repository: a chart and its image, a catalog app's image, a
  # test's fixture, an image two apps share, an image nobody's.
  d = n: "sha256:${lib.fixedWidthString 64 n ""}";
  fake = {
    charts."longhorn/longhorn" = {
      repo = "https://charts.longhorn.io/";
      version = "1.13.0";
    };
    images = {
      longhornio-longhorn-ui = {
        from = "chart:longhorn/longhorn";
        ref = "docker.io/longhornio/longhorn-ui:v1.13.0@${d "1"}";
      };
      vaultwarden = "docker.io/vaultwarden/server:1.37.5@${d "2"}";
      test-alpine = {
        from = "test";
        ref = "docker.io/library/alpine:3.22";
      };
      caddy = "docker.io/library/caddy:2@${d "3"}";
      mine = "docker.io/me/mine:1@${d "4"}";
      some-db = {
        major = false;
        ref = "docker.io/example/some-db:14@${d "5"}";
      };
    };
    releases.gateway-api = {
      version = "1.7.0";
      url = v: "https://e/v${v}/standard-install.yaml";
      tags = "https://github.com/kubernetes-sigs/gateway-api";
    };
  };
  fakeIndex = pinOwners.definitions {
    decisions = fake;
    catalogDirs = [ ../../catalog ];
  };
  fakeOwners = units.ownerOf fakeIndex;
  fakeRules = units.renovateRules {
    decisions = fake;
    index = fakeIndex;
  };
  ruleFor = name: lib.findFirst (r: r.groupName == name) null fakeRules;

  # A tampered config: one rule's line gone.
  nixlabConfig = builtins.readFile ../../renovate.json5;
  tampered =
    lib.replaceStrings [ "\"platform/longhorn\"" ] [ "\"platform/longhorn-old\"" ]
      nixlabConfig;
  bites =
    units.withBlock tampered (units.renovateBlock nixlabRules) != tampered
    && units.withBlock (lib.replaceStrings [ units.markers.begin ] [ "" ] nixlabConfig) "" == null;

  # Every pin the platform's hand map names exists in nixlab's pins (one
  # renamed or gone would leave its app's update to fall apart unnoticed).
  stale = lib.concatLists (
    lib.mapAttrsToList (
      name: p:
      lib.concatMap
        (
          section:
          map (pin: "platform/${name}: ${section}.${pin}") (
            lib.filter (pin: !(nixlab.decisions.${section} or { }) ? ${pin}) (p.${section} or [ ])
          )
        )
        [
          "images"
          "charts"
          "releases"
        ]
    ) pinOwners.platform
  );

  # Renovate's groups name exactly the owned pins Renovate reads: each in its
  # owner's group, none nobody owns.
  depOwner = lib.listToAttrs (
    lib.concatLists (
      lib.mapAttrsToList (
        n: def:
        let
          i = nixlab.decisions.images.${n};
          ref = if builtins.isString i then i else i.ref;
        in
        lib.optional (lib.hasInfix "@sha256:" ref) (lib.nameValuePair (units.imageDep ref) def)
      ) nixlabOwners.images
      ++ lib.mapAttrsToList (n: def: [
        (lib.nameValuePair (nixlab.decisions.charts.${n}.chart or (lib.last (lib.splitString "/" n))) def)
      ]) nixlabOwners.charts
      ++ lib.mapAttrsToList (
        n: def:
        let
          dep = units.releaseDep nixlab.decisions.releases.${n};
        in
        lib.optional (dep != null) (lib.nameValuePair dep def)
      ) nixlabOwners.releases
    )
  );
  baseRules = lib.filter (r: !(r ? matchUpdateTypes)) nixlabRules;
  grouped = lib.concatMap (
    r:
    map (dep: {
      inherit dep;
      def = r.groupName;
    }) r.matchDepNames
  ) baseRules;
  misgrouped = lib.filter (g: (depOwner.${g.dep} or null) != g.def) grouped;
  missing = lib.filter (dep: !lib.any (g: g.dep == dep) grouped) (lib.attrNames depOwner);
in
{
  renovate-groups =
    let
      problems = lib.filter (p: p != null) [
        (groupsProblem (nixlab // { config = ../../renovate.json5; }))
        (groupsProblem {
          config = ../../template/renovate.json5;
          decisions = import ../../template/pins/default.nix;
          catalogDirs = [
            ../../catalog
            ../../template/catalog
          ];
        })
      ];
    in
    pkgs.runCommand "renovate-groups" { } (
      if problems == [ ] then
        "touch $out"
      else
        ''
          cat <<'EOF'
          renovate.json5 (Renovate's groups, one update per app):
          ${lib.concatMapStringsSep "\n" (p: "  " + p) problems}
          EOF
          exit 1
        ''
    );

  update-units = expect "update-units" [
    # The grouping.
    (is (
      fakeOwners.charts."longhorn/longhorn" == "platform/longhorn"
      && fakeOwners.images.longhornio-longhorn-ui == "platform/longhorn"
    ) "a chart and its own image belong to the chart's service")
    (is (
      fakeOwners.images.vaultwarden == "catalog/vaultwarden"
    ) "a catalog app owns the image its entry names")
    (is (fakeOwners.releases.gateway-api == "platform/gateway") "a release belongs to its service")
    (is (
      !(fakeOwners.images ? test-alpine) && !(fakeOwners.images ? mine)
    ) "a test's fixture and an image nobody names are nobody's: updates of their own")
    (is (
      units.ownerOf {
        "platform/a".pins.images = [ "caddy" ];
        "platform/b".pins.images = [ "caddy" ];
      } == {
        images = { };
        charts = { };
        releases = { };
      }
    ) "an image two services share is nobody's: an update of its own")
    # Renovate's groups from it.
    (is (
      (ruleFor "platform/longhorn").matchDepNames == [
        "docker.io/longhornio/longhorn-ui"
        "longhorn"
      ]
    ) "Renovate: a chart and its image in one group")
    (is (
      (ruleFor "catalog/vaultwarden new versions").matchUpdateTypes == [
        "minor"
        "patch"
      ]
      && (ruleFor "catalog/vaultwarden new versions").matchDatasources == [ "docker" ]
    ) "Renovate: an app's new image tags in a group of their own (never merged by itself)")
    (is (
      lib.elem "kubernetes-sigs/gateway-api" (ruleFor "platform/gateway").matchDepNames
      && lib.elem "kubernetes-sigs/gateway-api" (ruleFor "platform/gateway new versions").matchDepNames
      && (ruleFor "platform/gateway new versions").matchDatasources == [ "github-tags" ]
    ) "Renovate: a release in its owner's group, its new versions with the new image tags")
    (is (
      units.releaseDep { tags = "https://github.com/a/b.git/"; } == "a/b"
      && units.releaseDep { tags = "https://e"; } == null
    ) "Renovate: a release by its GitHub repository; one elsewhere isn't read")
    (is (
      !lib.any (
        r:
        lib.elem "docker.io/me/mine" r.matchDepNames || lib.elem "docker.io/library/alpine" r.matchDepNames
      ) fakeRules
    ) "Renovate: nobody's pins in no group (a pull request each)")
    (is (
      misgrouped == [ ]
    ) "Renovate: each of nixlab's owned pins in its owner's group: ${builtins.toJSON misgrouped}")
    (is (missing == [ ]) "Renovate: no owned pin left out: ${builtins.toJSON missing}")
    (is (stale == [ ]) "lib/pin-owners.nix's platform map names only pins there are: ${toString stale}")
    (is bites "the renovate-groups check finds a stale group and missing markers")
    # The images that follow nixpkgs: their version never bumped by Renovate.
    (is (lib.sort lib.lessThan (pinOwners.followers nixlab) == followersOf "nixpkgs")
      "the images whose catalog entry follows nixpkgs (version.follows) are read from the entries themselves, not a hand-kept list"
    )
    (is
      (
        units.followRules {
          decisions = fake;
          followers = [
            "vaultwarden"
            "test-alpine"
          ];
        } == [
          {
            matchDepNames = [ "docker.io/vaultwarden/server" ];
            matchUpdateTypes = [
              "major"
              "minor"
              "patch"
            ];
            enabled = false;
          }
        ]
        &&
          units.followRules {
            decisions = fake;
            followers = [ ];
          } == [ ]
      )
      "Renovate: an image following nixpkgs gets no new versions (only digests), one without a digest isn't read"
    )
    (is
      (
        lib.sort lib.lessThan (pinOwners.followers (nixlab // { follows = "image"; }))
        == followersOf "image"
        &&
          units.followRules {
            decisions = fake;
            followers = [ ];
            imageFollowers = [ "vaultwarden" ];
          } == [
            {
              matchDepNames = [ "docker.io/vaultwarden/server" ];
              matchUpdateTypes = [
                "minor"
                "patch"
              ];
              automerge = true;
            }
          ]
      )
      "Renovate: an image its native package follows gets its new patch and minor versions merged by themselves (majors wait)"
    )
    # Every image an entry pins follows it, not only the one named like it
    # (catalog/immich.nix: version.follows = "nixpkgs", its server image,
    # its machine-learning half and its database all three).
    (is
      (
        let
          immichFollowers = pinOwners.followers nixlab;
        in
        lib.all (dep: lib.elem dep immichFollowers) [
          "ghcr.io/immich-app/immich-server"
          "ghcr.io/immich-app/immich-machine-learning"
          "ghcr.io/immich-app/postgres"
        ]
      )
      "Renovate: every image a version.follows = \"nixpkgs\" entry pins follows it (catalog/immich.nix's machine-learning half and its database too), none gets an independent update"
    )
    (is
      (
        let
          disabled = lib.concatMap (r: r.matchDepNames) (
            units.followRules {
              decisions = nixlab.decisions;
              followers = pinOwners.followers nixlab;
            }
          );
        in
        lib.all
          (
            dep:
            lib.all (
              r:
              !(r.groupName == "catalog/immich new versions" && lib.elem dep r.matchDepNames)
              || lib.elem dep disabled
            ) nixlabRules
          )
          [
            "ghcr.io/immich-app/immich-machine-learning"
            "ghcr.io/immich-app/postgres"
          ]
      )
      "Renovate: immich-machine-learning's and immich-postgres's own minor/patch group is overruled by the followers rule that comes after it"
    )
    # A database image's major version is pinned data (images.<name>.major =
    # false): no automated path proposes bumping it, for any entry that
    # pins one (catalog or platform alike).
    (is (
      units.majorPinRules { decisions = fake; } == [
        {
          matchDepNames = [ "docker.io/example/some-db" ];
          matchUpdateTypes = [ "major" ];
          enabled = false;
        }
      ]
    ) "Renovate: an image pinned with major = false never gets a major update rule")
    (is (units.majorPinRules { decisions = { }; } == [ ]) "Renovate: no major-pinned image, no rule")
    (is
      (
        let
          deps = lib.concatMap (r: r.matchDepNames) (units.majorPinRules { inherit (nixlab) decisions; });
        in
        lib.elem "docker.io/library/postgres" deps && lib.elem "ghcr.io/immich-app/postgres" deps
      )
      "Renovate: nixlab's own database images (platform's postgres, catalog/immich's) are pinned major, generically from pins/default.nix, not a hand-kept list"
    )
  ];
}
