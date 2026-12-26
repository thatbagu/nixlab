# packages.x86_64-linux.catalog-site: the website's Apps page builds its
# cards from this (tools/ci/apps-page.py), and nothing else: every field
# below is the entry's own catalog data, nothing derived twice.
#   $out/catalog.json  a list, sorted by category then name: { name; title
#                       (meta.title or null); kind ("app" or "core");
#                       category; description; homepage; guide ("<page>.html"
#                       or "<page>.html#<anchor>", or null); settings
#                       ("apps/<name>.html", or null for a core entry); enable
#                       ("apps.<name>.enable = true;", apps only); choice
#                       (how it's chosen: the setting and its alternatives,
#                       or the switch that turns it on - core entries only);
#                       icon ("icons/<name>.svg" or null); runtimes (meta's
#                       runtimesOf: the same function modules/apps/catalog.nix
#                       uses, not re-derived; apps only); tier - an app's own,
#                       "popular" or "standard" (docs/catalog-entries.md,
#                       "Catalog tiers"), or a swappable core provider's own,
#                       "core" or "standard" (same doc, "Core provider
#                       tiers"); null for a fixed platform service (below),
#                       which isn't swappable at all. A core entry is
#                       either a swappable provider of one of the core
#                       services behind one interface (dns.provider,
#                       sso.provider, gateway.implementation, gitops.engine,
#                       network.stack: modules/interfaces.nix, each
#                       provider's own providers/<name>/{contract,meta}.nix)
#                       or a fixed platform service
#                       (lib/cluster/platform-services.nix): every lab runs
#                       some of these, which the apps alone don't show.
#   $out/icons/<name>.svg  each icon any entry names (pins' icons,
#                       lib/default.nix), fetched by its pinned hash
{
  pkgs,
  lib,
  # nixlab's catalog (lib/catalog/catalog.nix, through lib/default.nix):
  # entries, runtimesOf.
  catalog,
  # The pinned icons (lib/default.nix icons, pins/default.nix icons): by
  # name, { urls; hash; curlOptsList; } (lib/pins.nix: two mirrors, a
  # longer curl retry).
  icons,
  # The core services behind one interface, and the Kubernetes backends
  # (modules/interfaces.nix, through lib/default.nix): each axis' loaded
  # modules (providers/engines/stacks, with their own title, description,
  # homepage, icon).
  interfaces,
  # The platform services (lib/cluster/platform-services.nix, through
  # lib/default.nix): title, description, homepage, icon, switch, apps.
  platformServices,
}:

let
  inherit (catalog) entries;
  names = lib.attrNames entries;

  # Every axis with a second choice beside its runtime (the lab's DNS,
  # single sign-on, the Gateway API's implementation, the GitOps engine,
  # the pod network): one card per provider/engine/stack, kind = "core".
  # `group` is whichever of providers/engines/stacks that axis' own
  # interface module has (modules/interfaces.nix's providersOf/
  # implementationsOf fallback chain, reused here for the data itself, not
  # just the names): the vocabulary differs by axis, the shape (title,
  # description, homepage, icon) doesn't. `category` and the choices.md
  # anchor aren't structured data anywhere else (the docs' own headings
  # aren't machine-readable), so they're one line each here; a wrong
  # anchor is caught by the CI lint job's own link checker
  # (tools/ci/build-site.sh).
  # `setting` is each axis' own vars.nix setting (dns.provider's and
  # sso.provider's are also modules/core/{dns,sso}/default.nix's own
  # docs.provider.setting, a genuine second axis beside the runtime;
  # gateway's is new there too - modules/core/gateway/default.nix. GitOps
  # and the network stack have no runtime axis of their own (Kubernetes
  # only), so their setting is only here, beside `category` and the
  # choices.md anchor: neither is structured data anywhere else either).
  axes = [
    {
      key = "core-dns";
      category = "DNS";
      setting = "dns.provider";
      anchor = "dns-provider-pi-hole-blocky-adguard-home-or-technitium-dns-server";
    }
    {
      key = "core-sso";
      category = "Single sign-on";
      setting = "sso.provider";
      anchor = "login-sso-or-per-app-login";
    }
    {
      key = "core-gateway";
      category = "Gateway";
      setting = "gateway.implementation";
      anchor = "gateway-traefik-or-ciliums";
    }
    {
      key = "gitops";
      category = "GitOps";
      setting = "gitops.engine";
      anchor = "gitops-argo-cd-flux-or-none";
    }
    {
      key = "network";
      category = "Network";
      setting = "network.stack";
      anchor = "network-stack-flannel-or-cilium";
    }
  ];
  groupOf = m: m.providers or m.engines or m.stacks or { };
  # dns's/sso's/gateway's providers are titled `title` (core/dns's own
  # pattern); GitOps' engines and the network stacks are titled `name`
  # (their only axis: no separate runtime/provider split to need both).
  titleOf = p: p.title or p.name;

  coreProviderEntries = lib.concatMap (
    axis:
    let
      m = interfaces.modules.${axis.key};
      group = groupOf m;
      inherit (axis) setting;
      providerNames = lib.attrNames group;
      alternativesOf = p: map (o: titleOf group.${o}) (lib.filter (o: o != p) providerNames);
    in
    map (p: {
      name = "${axis.key}-${p}";
      title = titleOf group.${p};
      kind = "core";
      inherit (axis) category;
      inherit (group.${p}) description homepage tier;
      icon = "icons/${group.${p}.icon}.svg";
      guide = "choices.html#${axis.anchor}";
      settings = null;
      # The vars.nix line that picks it (shown and copied like an app's
      # enable line), and the other choices for the same setting.
      enable = ''${setting} = "${p}";'';
      alternatives = alternativesOf p;
      note = null;
      choice =
        let
          alternatives = alternativesOf p;
        in
        ''${setting} = "${p}";''
        + lib.optionalString (
          alternatives != [ ]
        ) " Alternatives: ${lib.concatStringsSep ", " alternatives}.";
    }) providerNames
  ) axes;

  # Every provider/engine/stack name, across every axis: a platform service
  # whose own `apps` names one (pihole's "pihole", the gateway's "traefik")
  # is that provider's card above already, not listed twice.
  allProviderNames = lib.unique (
    lib.concatMap (axis: lib.attrNames (groupOf interfaces.modules.${axis.key})) axes
  );

  # The platform services (lib/cluster/platform-services.nix): a card for
  # every one with a switch of its own (switch == null: always-on glue,
  # secrets and web-uis, not a distinct "part") that isn't already a
  # provider's own card above.
  platformCoreEntries = lib.concatLists (
    lib.mapAttrsToList (
      name: svc:
      lib.optional (svc.switch != null && !lib.any (app: lib.elem app allProviderNames) svc.apps) {
        name = "platform-${name}";
        kind = "core";
        category = "Platform";
        inherit (svc) title description homepage;
        icon = "icons/${svc.icon}.svg";
        guide = "platform-services.html";
        settings = null;
        # Not swappable at all (never a `providers/`-style axis): no tier.
        tier = null;
        enable = "${svc.switch} = true;";
        alternatives = [ ];
        note = svc.switchNote or null;
        choice =
          "Turned on with `${svc.switch}`." + lib.optionalString (svc ? switchNote) " ${svc.switchNote}";
      }
    ) platformServices.services
  );

  usedAppIcons = lib.unique (
    lib.filter (i: i != null) (map (n: entries.${n}.meta.icon or null) names)
  );
  usedCoreIcons = lib.unique (
    map (e: lib.removeSuffix ".svg" (lib.removePrefix "icons/" e.icon)) coreProviderEntries
    ++ lib.concatMap (
      name:
      lib.optional (
        platformServices.services.${name}.switch != null
        && !lib.any (app: lib.elem app allProviderNames) platformServices.services.${name}.apps
      ) platformServices.services.${name}.icon
    ) (lib.attrNames platformServices.services)
  );
  usedIcons = lib.unique (usedAppIcons ++ usedCoreIcons);

  # meta.guide ("./nextcloud.md", relative to docs/) as the website spells
  # it ("nextcloud.html", relative to docs/ too: tools/ci/apps-page.py
  # reads it as "docs/${guide}").
  guideOf =
    m: if m ? guide then "${lib.removeSuffix ".md" (lib.removePrefix "./" m.guide)}.html" else null;
  entryOf =
    n:
    let
      m = entries.${n}.meta;
    in
    {
      name = n;
      title = m.title or null;
      kind = "app";
      inherit (m)
        category
        description
        homepage
        tier
        ;
      guide = guideOf m;
      settings = "apps/${n}.html";
      enable = "apps.${n}.enable = true;";
      icon = if m ? icon then "icons/${m.icon}.svg" else null;
      runtimes = catalog.runtimesOf entries.${n};
    };
  sorted = lib.sort (a: b: a.category < b.category || (a.category == b.category && a.name < b.name)) (
    map entryOf names ++ coreProviderEntries ++ platformCoreEntries
  );
  catalogJson = pkgs.writeText "catalog.json" (builtins.toJSON sorted);
in
pkgs.runCommand "catalog-site"
  {
    # The entries as plain Nix data (tests/unit/catalog-site.nix): reading
    # it doesn't build the derivation (no network needed to check it).
    passthru.entries = sorted;
    # Every icon an entry uses, read the same way (`nix run .#fix`,
    # tools/ops/update.sh icon_pins: what pins/default.nix icons.names and
    # pins/lock.json icons.hashes must cover).
    passthru.usedIcons = usedIcons;
  }
  (
    ''
      mkdir -p $out/icons
      cp ${catalogJson} $out/catalog.json
    ''
    + lib.concatMapStrings (i: ''
      cp ${
        pkgs.fetchurl {
          inherit (icons.${i}) urls hash curlOptsList;
          # "icon-${i}.svg", not "${i}.svg" (fetchurl's own default, the
          # basename of its first url): so CI's push-downloads action
          # (.github/actions/push-downloads) can tell an icon fetch from
          # anything else built in the same job, and push it to the binary
          # cache too (a 503 then only matters for a brand-new icon).
          name = "icon-${i}.svg";
        }
      } $out/icons/${i}.svg
    '') usedIcons
  )
