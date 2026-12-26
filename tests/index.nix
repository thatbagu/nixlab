# Which definitions each hand-written check tests (lib.testIndex,
# tests/generate): <check> = { definitions = [ "<kind>/<name>" ]; sources =
# [ the check's own files ]; }. A check's sources count for each of its
# definitions (a change to its test file runs it). A check not here is
# affected by anything (lib.testIndexUnmapped lists them); a generated check
# says its definition itself. Names and paths only: nothing here may read a
# lab or a render. entries: the catalog's entries (their attributes, to name
# the ones a check goes through all of).
{ lib, entries }:

let
  catalog = names: map (n: "catalog/${n}") names;
  # Entries a check goes through every one of, by what they have.
  allWith = attr: catalog (lib.attrNames (lib.filterAttrs (_: e: e ? ${attr}) entries));
  every = catalog (lib.attrNames entries);
  # Every name a VM test file is called with: the file, and how it's registered.
  vm = file: [
    "tests/vm/${file}"
    "tests/vm/default.nix"
  ];
  platform = names: map (n: "platform/${n}") names;
  interface = names: map (n: "interface/${n}") names;
  # Every platform service with a pin of its own (lib/pin-owners.nix): its
  # pins, and every VM test's preloaded images, are checked once for all of
  # pins/default.nix (tests/unit/pins.nix, tests/unit/vm-images.nix),
  # registered for each instead of duplicated (tests/generate/platform.nix).
  pinnedPlatform = platform [
    "adguard"
    "app-backups"
    "backups"
    "blocky"
    "cert-manager"
    "ddns"
    "edge"
    "externaldns"
    "gateway"
    "longhorn"
    "metallb"
    "monitoring"
    "pihole"
    "technitium"
    "vpn"
  ];
in
{
  # The catalog (tests/unit/catalog*.nix, tests/vm/catalog*.nix).
  catalog = {
    definitions = catalog [
      "jellyfin"
      "uptime-kuma"
      "vaultwarden"
    ];
    sources = [ "tests/unit/catalog.nix" ];
  };
  catalog-refused = {
    definitions = catalog [
      "forgejo"
      "jellyfin"
      "nextcloud"
      "signal-proxy"
      "telegram-proxy"
      "vaultwarden"
    ];
    sources = [ "tests/unit/catalog.nix" ];
  };
  # Each entry with both sides; each with a NixOS form.
  catalog-parity = {
    definitions = lib.intersectLists (allWith "native") (allWith "kubernetes");
    sources = [
      "tests/unit/catalog.nix"
      "tests/catalog/"
    ];
  };
  # Each entry with a version (which side follows which).
  catalog-versions = {
    definitions = allWith "version";
    sources = [ "tests/unit/catalog.nix" ];
  };
  catalog-units = {
    definitions = allWith "native";
    sources = [ "tests/unit/catalog.nix" ];
  };
  catalog-state = {
    definitions = allWith "native";
    sources = [ "tests/unit/catalog.nix" ];
  };
  catalog-k8s = {
    definitions = catalog [
      "forgejo"
      "jellyfin"
      "nextcloud"
      "signal-proxy"
      "uptime-kuma"
      "vaultwarden"
    ];
    sources = [ "tests/unit/catalog-runtimes.nix" ];
  };
  catalog-entries = {
    definitions = catalog [
      "jellyfin"
      "signal-proxy"
      "telegram-proxy"
      "vaultwarden"
    ];
    sources = [
      "tests/unit/catalog-runtimes.nix"
      "tests/catalog/"
    ];
  };
  # Generic over every entry without a Kubernetes side of its own (it runs
  # there as a NixOS image, allowed per app): registered for all of them,
  # not duplicated per entry (tests/generate/catalog.nix).
  catalog-nixos-images = {
    definitions = catalog (
      lib.attrNames (lib.filterAttrs (_: e: e ? native && !(e ? kubernetes)) entries)
    );
    sources = [ "tests/unit/catalog-runtimes.nix" ];
  };
  # Every pin, and every VM test's preloaded images, checked once for all
  # of pins/default.nix: registered for each platform service with a pin of
  # its own, not duplicated per service (tests/generate/platform.nix).
  pins = {
    definitions = pinnedPlatform;
    sources = [ "tests/unit/pins.nix" ];
  };
  pins-lock = {
    definitions = pinnedPlatform;
    sources = [ "tests/unit/pins.nix" ];
  };
  vm-images-complete = {
    definitions = pinnedPlatform;
    sources = [ "tests/unit/vm-images.nix" ];
  };
  catalog-forgejo = {
    definitions = catalog [ "forgejo" ];
    sources = [ "tests/unit/catalog-apps.nix" ];
  };
  catalog-vaultwarden = {
    definitions = catalog [ "vaultwarden" ];
    sources = [ "tests/unit/catalog-apps.nix" ];
  };
  catalog-nextcloud = {
    definitions = catalog [ "nextcloud" ];
    sources = [ "tests/unit/catalog-apps.nix" ];
  };
  catalog-uptime-kuma = {
    definitions = catalog [ "uptime-kuma" ];
    sources = [ "tests/unit/catalog-apps.nix" ];
  };
  catalog-entry-secrets = {
    definitions = allWith "secrets";
    sources = [ "tests/unit/catalog-apps.nix" ];
  };
  # docs/catalog.md: every entry's page.
  catalog-docs = {
    definitions = every;
    sources = [
      "tests/unit/docs.nix"
      "catalog/_page.nix"
      "docs/catalog.md"
    ];
  };
  catalog-reference = {
    definitions = every;
    sources = [
      "tests/unit/docs.nix"
      "catalog/_page.nix"
    ];
  };
  # docs/apps/<name>.md: every entry's own page.
  apps-docs = {
    definitions = every;
    sources = [
      "tests/unit/docs.nix"
      "catalog/_apps-page.nix"
      "modules/vars/options-model.nix"
      "docs/apps/"
    ];
  };
  apps-reference = {
    definitions = every;
    sources = [
      "tests/unit/docs.nix"
      "catalog/_apps-page.nix"
      "modules/vars/options-model.nix"
    ];
  };
  # docs/SUMMARY.md: its apps list (BEGIN/END nixlab apps) matches the
  # catalog, written there by `nix run .#fix`.
  apps-summary = {
    definitions = every;
    sources = [
      "tests/unit/apps-summary.nix"
      "docs/SUMMARY.md"
    ];
  };
  # docs/apps/<name>.md: every setting the entry has (the common ones that
  # apply to it, and its own), not just the ones catalog/_apps-page.nix
  # happens to render.
  apps-settings = {
    definitions = every;
    sources = [
      "tests/unit/apps-settings.nix"
      "catalog/_apps-page.nix"
      "modules/vars/options-model.nix"
      "modules/vars/options.nix"
      "docs/apps/"
    ];
  };
  # docs/credits.md: the flake inputs, pins/default.nix and every catalog
  # entry's own homepage.
  credits-reference = {
    definitions = every ++ pinnedPlatform;
    sources = [
      "tests/unit/docs.nix"
      "lib/build/credits-page.nix"
      "lib/pin-owners.nix"
      "flake.lock"
      "pins/default.nix"
    ];
  };
  credits-docs = {
    definitions = every ++ pinnedPlatform;
    sources = [
      "tests/unit/docs.nix"
      "lib/build/credits-page.nix"
      "lib/pin-owners.nix"
      "flake.lock"
      "pins/default.nix"
      "docs/credits.md"
    ];
  };
  # Generic over every catalog entry with data (its volumes and handover
  # render: claims, a chart's values, the takeover Job, each GitOps engine
  # and without one): registered for all of them, not duplicated per entry.
  handover-volumes = {
    definitions = allWith "volumes";
    sources = [ "tests/unit/handover-volumes.nix" ];
  };
  sso-apps = {
    definitions = catalog [
      "forgejo"
      "nextcloud"
      "vaultwarden"
    ];
    sources = [ "tests/unit/sso.nix" ];
  };
  # The providers contract itself (core-dns's first assertion is
  # registered the same way, under "core-dns").
  sso-contract = {
    definitions = interface [ "sso" ];
    sources = [ "tests/unit/sso.nix" ];
  };
  # Its modules come only through the top-level evaluation (step F).
  sso-top-level = {
    definitions = interface [ "sso" ];
    sources = [ "tests/unit/sso.nix" ];
  };
  vm-catalog-1 = {
    definitions = catalog [
      "forgejo"
      "jellyfin"
      "uptime-kuma"
      "vaultwarden"
    ];
    sources = vm "catalog.nix";
  };
  vm-catalog-2 = {
    definitions = catalog [ "nextcloud" ];
    sources = vm "catalog.nix";
  };
  vm-catalog-vaultwarden = {
    definitions = catalog [ "vaultwarden" ];
    sources = vm "catalog-vaultwarden.nix";
  };
  # The import contract's own generated test (tests/generate/catalog-
  # import.nix): its sources too, since a change there can change either.
  vm-catalog-import-vaultwarden = {
    definitions = catalog [ "vaultwarden" ];
    sources = vm "catalog-import-vaultwarden.nix" ++ [ "tests/generate/catalog-import.nix" ];
  };
  vm-catalog-import-navidrome = {
    definitions = catalog [ "navidrome" ];
    sources = vm "catalog-import-navidrome.nix" ++ [ "tests/generate/catalog-import.nix" ];
  };
  vm-catalog-import-forgejo = {
    definitions = catalog [ "forgejo" ];
    sources = vm "catalog-import-forgejo.nix" ++ [ "tests/generate/catalog-import.nix" ];
  };
  vm-catalog-import-jellyfin = {
    definitions = catalog [ "jellyfin" ];
    sources = vm "catalog-import-jellyfin.nix" ++ [ "tests/generate/catalog-import.nix" ];
  };
  vm-catalog-import-uptime-kuma = {
    definitions = catalog [ "uptime-kuma" ];
    sources = vm "catalog-import-uptime-kuma.nix" ++ [ "tests/generate/catalog-import.nix" ];
  };
  vm-catalog-import-audiobookshelf = {
    definitions = catalog [ "audiobookshelf" ];
    sources = vm "catalog-import-audiobookshelf.nix" ++ [ "tests/generate/catalog-import.nix" ];
  };
  vm-catalog-import-home-assistant = {
    definitions = catalog [ "home-assistant" ];
    sources = vm "catalog-import-home-assistant.nix" ++ [ "tests/generate/catalog-import.nix" ];
  };
  vm-catalog-import-nextcloud = {
    definitions = catalog [ "nextcloud" ];
    sources = vm "catalog-import-nextcloud.nix" ++ [ "tests/generate/catalog-import.nix" ];
  };
  vm-catalog-import-immich = {
    definitions = catalog [ "immich" ];
    sources = vm "catalog-import-immich.nix" ++ [ "tests/generate/catalog-import.nix" ];
  };
  vm-nixos-images = {
    definitions = catalog [ "nextcloud" ];
    sources = vm "nixos-images.nix";
  };
  vm-catalog-forgejo = {
    definitions = catalog [ "forgejo" ];
    sources = vm "catalog-forgejo.nix";
  };
  vm-native-app = {
    definitions = catalog [ "uptime-kuma" ];
    sources = vm "native-app.nix";
  };

  # The platform's services with a check of their own. core-<dir>'s first
  # assertion (coreParity) is the interface's "every implementation
  # provides it": registered here for the interface, not duplicated
  # (tests/generate/interface.nix).
  core-dns = {
    definitions =
      interface [ "dns" ]
      ++ platform [
        "blocky"
        "pihole"
        "adguard"
        "technitium"
        "externaldns"
      ];
    sources = [ "tests/unit/core-dns.nix" ];
  };
  # Blocky (dns.provider = "blocky") on Kubernetes and natively, and the
  # provider's switch (the interface's docs.provider.switch.test).
  vm-dns-blocky = {
    definitions = [ "platform/blocky" ];
    sources = vm "dns-blocky.nix";
  };
  vm-dns-blocky-native = {
    definitions = interface [ "dns" ];
    sources = vm "dns-blocky-native.nix";
  };
  # AdGuard Home (dns.provider = "adguard") on Kubernetes and natively.
  vm-dns-adguard = {
    definitions = [ "platform/adguard" ];
    sources = vm "dns-adguard.nix";
  };
  vm-dns-adguard-native = {
    definitions = interface [ "dns" ];
    sources = vm "dns-adguard-native.nix";
  };
  # Technitium DNS Server (dns.provider = "technitium") on Kubernetes and
  # natively.
  vm-dns-technitium = {
    definitions = [ "platform/technitium" ];
    sources = vm "dns-technitium.nix";
  };
  vm-dns-technitium-native = {
    definitions = interface [ "dns" ];
    sources = vm "dns-technitium-native.nix";
  };
  vm-dns-provider-switch = {
    definitions =
      interface [ "dns" ]
      ++ platform [
        "pihole"
        "adguard"
        "technitium"
      ];
    sources = vm "dns-provider-switch.nix";
  };
  core-gateway = {
    definitions = interface [ "gateway" ] ++ [ "platform/gateway" ];
    sources = [ "tests/unit/core-gateway.nix" ];
  };
  gateway = {
    definitions = [ "platform/gateway" ];
    sources = [ "tests/unit/gateway.nix" ];
  };
  gateway-health = {
    definitions = [ "platform/gateway" ];
    sources = [ "tests/unit/gateway.nix" ];
  };
  gateway-handover = {
    definitions = [ "platform/gateway" ];
    sources = [ "tests/unit/gateway-handover.nix" ];
  };
  vm-gateway = {
    definitions = [ "platform/gateway" ];
    sources = vm "gateway.nix";
  };
  vm-gateway-switch = {
    definitions = [ "platform/gateway" ];
    sources = vm "gateway-switch.nix";
  };
  core-monitoring = {
    definitions = interface [ "monitoring" ] ++ [ "platform/monitoring" ];
    sources = [ "tests/unit/core-monitoring.nix" ];
  };
  monitoring = {
    definitions = [ "platform/monitoring" ];
    sources = [ "tests/unit/monitoring.nix" ];
  };
  monitoring-rules = {
    definitions = [ "platform/monitoring" ];
    sources = [
      "tests/unit/monitoring.nix"
      "tests/promtool/"
    ];
  };
  alerts-reference = {
    definitions = [ "platform/monitoring" ];
    sources = [ "tests/unit/docs.nix" ];
  };
  alerts-docs = {
    definitions = [ "platform/monitoring" ];
    sources = [
      "tests/unit/docs.nix"
      "docs/alerts.md"
    ];
  };
  vm-monitoring = {
    definitions = [ "platform/monitoring" ];
    sources = vm "monitoring.nix";
  };
  vm-monitoring-full = {
    definitions = [ "platform/monitoring" ];
    sources = vm "monitoring.nix";
  };
  vm-native-monitoring = {
    definitions = [ "platform/monitoring" ];
    sources = vm "native-monitoring.nix";
  };
  core-vpn = {
    definitions = interface [ "vpn" ] ++ [ "platform/vpn" ];
    sources = [ "tests/unit/core-vpn.nix" ];
  };
  vpn = {
    definitions = [ "platform/vpn" ];
    sources = [ "tests/unit/vpn.nix" ];
  };
  vpn-caddy-sites = {
    definitions = [ "platform/vpn" ];
    sources = [ "tests/unit/vpn.nix" ];
  };
  vpn-certs = {
    definitions = [ "platform/vpn" ];
    sources = [ "tests/unit/vpn.nix" ];
  };
  vpn-setup-config = {
    definitions = [ "platform/vpn" ];
    sources = [ "tests/unit/vpn.nix" ];
  };
  vm-native-vpn = {
    definitions = [ "platform/vpn" ];
    sources = vm "native-vpn.nix";
  };
  core-status = {
    definitions = interface [ "status" ] ++ [ "platform/status-page" ];
    sources = [ "tests/unit/core-status.nix" ];
  };
  status-page = {
    definitions = [ "platform/status-page" ];
    sources = [ "tests/unit/monitoring.nix" ];
  };
  vm-status-page = {
    definitions = [ "platform/status-page" ];
    sources = vm "status-page.nix";
  };
  # Every platform service and interface has docs (tests/unit/docs-fields.nix).
  docs-fields = {
    definitions =
      platform [
        "adguard"
        "app-backups"
        "backups"
        "blocky"
        "ca-page"
        "cert-manager"
        "ddns"
        "edge"
        "externaldns"
        "gateway"
        "longhorn"
        "metallb"
        "monitoring"
        "pihole"
        "secrets"
        "technitium"
        "vpn"
        "web-uis"
      ]
      ++ interface [
        "dns"
        "status"
        "gateway"
        "vpn"
        "monitoring"
        "gitops"
        "network"
      ];
    sources = [
      "tests/unit/docs-fields.nix"
      "modules/k8s/interface.nix"
    ];
  };
  # docs/platform-services.md: every platform service's own docs fields.
  platform-services-reference = {
    definitions = platform [
      "adguard"
      "app-backups"
      "backups"
      "blocky"
      "ca-page"
      "cert-manager"
      "ddns"
      "edge"
      "externaldns"
      "gateway"
      "longhorn"
      "metallb"
      "monitoring"
      "pihole"
      "secrets"
      "technitium"
      "vpn"
      "web-uis"
    ];
    sources = [
      "tests/unit/docs.nix"
      "modules/k8s/platform/_page.nix"
      "lib/cluster/platform-services.nix"
    ];
  };
  platform-services-docs = {
    definitions = platform [
      "adguard"
      "app-backups"
      "backups"
      "blocky"
      "ca-page"
      "cert-manager"
      "ddns"
      "edge"
      "externaldns"
      "gateway"
      "longhorn"
      "metallb"
      "monitoring"
      "pihole"
      "secrets"
      "technitium"
      "vpn"
      "web-uis"
    ];
    sources = [
      "tests/unit/docs.nix"
      "modules/k8s/platform/_page.nix"
      "lib/cluster/platform-services.nix"
      "docs/platform-services.md"
    ];
  };
  # docs/interfaces.md: every interface's own docs fields.
  interfaces-reference = {
    definitions = interface [
      "dns"
      "status"
      "gateway"
      "vpn"
      "monitoring"
      "gitops"
      "network"
    ];
    sources = [
      "tests/unit/docs.nix"
      "modules/core/_page.nix"
      "lib/default.nix"
    ];
  };
  interfaces-docs = {
    definitions = interface [
      "dns"
      "status"
      "gateway"
      "vpn"
      "monitoring"
      "gitops"
      "network"
    ];
    sources = [
      "tests/unit/docs.nix"
      "modules/core/_page.nix"
      "lib/default.nix"
      "docs/interfaces.md"
    ];
  };
  # The switch's own VM test (docs.switch.test, modules/k8s/interface.nix):
  # registered under the interface, no new VM test here
  # (tests/generate/interface.nix).
  vm-gitops-switch = {
    definitions = [ "interface/gitops" ];
    sources = vm "gitops-switch.nix";
  };
}
