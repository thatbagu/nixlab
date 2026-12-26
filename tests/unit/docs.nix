# Generated documentation (docs/cli.md, docs/catalog.md,
# docs/platform-services.md, docs/interfaces.md, docs/alerts.md,
# docs/options/, docs/apps/) and that the pages in docs/ match it.
{
  catalogPage,
  platformServicesPage,
  interfacesPage,
  cliReferencePage,
  pkgs,
}:

let
  inherit (pkgs) lib;
  nixlabDeps = import ../nixlab-deps.nix { inherit lib; };
  # modules/vars/doc.nix (optionsPages, optionsModel below) evaluates
  # options.nix, whose aspects' enums read nixlab.core: nixlabDeps' own
  # nixlab already has it (tests/nixlab-deps.nix).
  inherit (nixlabDeps) nixlab;
  # docs/alerts.md, generated from the alert rules
  # (modules/core/monitoring/alerts-page.nix, which fails on an alert
  # without the annotations it needs, naming it and its file).
  alertsPage = pkgs.writeText "alerts.md" (
    import ../../modules/core/monitoring/alerts-page.nix {
      inherit lib;
      inherit (nixlab) strings;
    }
  );
  # docs/options/, from the typed settings (modules/vars/doc.nix).
  optionsPages = import ../../modules/vars/doc.nix {
    inherit pkgs nixlab;
  };
  # The same option tree, for docs/apps/'s "Its own settings" and
  # "Settings every app has" (modules/vars/options-model.nix).
  optionsModel = import ../../modules/vars/options-model.nix { inherit pkgs nixlab; };
  # docs/apps/, one page per catalog entry (catalog/_apps-page.nix).
  appsPages = import ../../catalog/_apps-page.nix {
    inherit pkgs lib optionsModel;
    inherit (nixlabDeps) handover interfaces;
  };
  # docs/credits.md, from flake.lock, pins/default.nix and the catalog's
  # own homepages (lib/build/credits-page.nix).
  flakeLock = builtins.fromJSON (builtins.readFile ../../flake.lock);
  pinsDecisions = import ../../pins/default.nix;
  pinOwnersLib = import ../../lib/pin-owners.nix { inherit lib; };
  creditsPage = pkgs.writeText "credits.md" (
    import ../../lib/build/credits-page.nix {
      inherit lib;
      flakeInputs = lib.mapAttrs (
        _: node: flakeLock.nodes.${node}.locked
      ) flakeLock.nodes.${flakeLock.root}.inputs;
      pins = pinsDecisions;
      pinOwners = pinOwnersLib.definitions {
        decisions = pinsDecisions;
        catalogDirs = [ ../../catalog ];
      };
      catalog = nixlab.catalog.entries;
      influences = import ../../lib/credits-influences.nix;
    }
  );
in
{
  # docs/cli.md, generated from the commands (tools/cli.nix): every node
  # command shows with per-app backups and Longhorn backups on.
  cli-reference = cliReferencePage;
  # The page in docs/ is that one (`nix run .#fix` regenerates it).
  cli-docs = pkgs.runCommand "cli-docs" { } ''
    diff -u ${../../docs/cli.md} ${cliReferencePage} || { echo "docs/cli.md is out of date: run \`nix run .#fix\`"; exit 1; }
    touch $out
  '';
  # docs/catalog.md, generated from catalog/ (catalog/_page.nix).
  catalog-reference = catalogPage;
  catalog-docs = pkgs.runCommand "catalog-docs" { } ''
    diff -u ${../../docs/catalog.md} ${catalogPage} || { echo "docs/catalog.md is out of date: run \`nix run .#fix\`"; exit 1; }
    touch $out
  '';
  # docs/platform-services.md, from the platform services' own docs fields
  # (modules/k8s/platform/_page.nix).
  platform-services-reference = platformServicesPage;
  platform-services-docs = pkgs.runCommand "platform-services-docs" { } ''
    diff -u ${../../docs/platform-services.md} ${platformServicesPage} || { echo "docs/platform-services.md is out of date: run \`nix run .#fix\`"; exit 1; }
    touch $out
  '';
  # docs/interfaces.md, from the interfaces' own docs fields
  # (modules/core/_page.nix).
  interfaces-reference = interfacesPage;
  interfaces-docs = pkgs.runCommand "interfaces-docs" { } ''
    diff -u ${../../docs/interfaces.md} ${interfacesPage} || { echo "docs/interfaces.md is out of date: run \`nix run .#fix\`"; exit 1; }
    touch $out
  '';
  # docs/alerts.md, from the alert rules.
  alerts-reference = alertsPage;
  alerts-docs = pkgs.runCommand "alerts-docs" { } ''
    diff -u ${../../docs/alerts.md} ${alertsPage} || { echo "docs/alerts.md is out of date: run \`nix run .#fix\`"; exit 1; }
    touch $out
  '';
  # docs/options/ matches the typed settings (modules/vars/options.nix).
  options-doc = pkgs.runCommand "options-doc" { } ''
    diff -ru ${../../docs/options} ${optionsPages} \
      || { echo "docs/options/ is out of date: run \`nix run .#fix\`"; exit 1; }
    touch $out
  '';
  # docs/apps/, one page per catalog entry (catalog/_apps-page.nix).
  apps-reference = appsPages;
  apps-docs = pkgs.runCommand "apps-docs" { } ''
    diff -ru ${../../docs/apps} ${appsPages} \
      || { echo "docs/apps/ is out of date: run \`nix run .#fix\`"; exit 1; }
    touch $out
  '';
  # docs/credits.md, from flake.lock, pins/default.nix and the catalog's
  # own homepages (lib/build/credits-page.nix).
  credits-reference = creditsPage;
  credits-docs = pkgs.runCommand "credits-docs" { } ''
    diff -u ${../../docs/credits.md} ${creditsPage} || { echo "docs/credits.md is out of date: run \`nix run .#fix\`"; exit 1; }
    touch $out
  '';

  # The DNS aspect is self-contained (docs/architecture-direction.md, "One
  # folder per feature"): every dns.* setting vars.nix sees is declared in
  # modules/core/dns/options.nix (imported by modules/vars/options.nix),
  # not scattered into modules/vars/options.nix itself. Removing the
  # aspect's folder would leave none of these dangling: the whole `dns`
  # option, and every setting under it, comes from there alone.
  core-dns-options-self-contained =
    let
      names = map (o: o.name) (
        lib.filter (o: o.name == "dns" || lib.hasPrefix "dns." o.name) optionsModel.docs
      );
      expected = [
        "dns"
        "dns.address"
        "dns.dnssec"
        "dns.enable"
        "dns.node"
        "dns.provider"
      ];
    in
    pkgs.runCommand "core-dns-options-self-contained" { } (
      if names == expected then
        "touch $out"
      else
        throw "dns's settings are ${builtins.toJSON names}, expected exactly ${builtins.toJSON expected}: modules/core/dns/options.nix should be the only place declaring dns.* (docs/architecture-direction.md, \"One folder per feature\")"
    );

  # The gateway aspect is self-contained the same way (docs/architecture-
  # direction.md, "One folder per feature"): every gateway.* setting
  # vars.nix sees is declared in modules/core/gateway/options.nix (imported
  # by modules/vars/options.nix), not scattered into modules/vars/
  # options.nix itself. ingress.enable stays there on purpose (the
  # Kubernetes layer's on/off switch, not this aspect's placement or
  # implementation: modules/core/gateway/options.nix's own header).
  core-gateway-options-self-contained =
    let
      names = map (o: o.name) (
        lib.filter (o: o.name == "gateway" || lib.hasPrefix "gateway." o.name) optionsModel.docs
      );
      expected = [
        "gateway"
        "gateway.address"
        "gateway.implementation"
        "gateway.node"
      ];
    in
    pkgs.runCommand "core-gateway-options-self-contained" { } (
      if names == expected then
        "touch $out"
      else
        throw "gateway's settings are ${builtins.toJSON names}, expected exactly ${builtins.toJSON expected}: modules/core/gateway/options.nix should be the only place declaring gateway.* (docs/architecture-direction.md, \"One folder per feature\")"
    );

  # Single sign-on is self-contained too (docs/architecture-direction.md,
  # "One folder per feature"): every sso.* setting vars.nix sees is
  # declared in modules/core/sso/options.nix (imported by
  # modules/vars/options.nix), not scattered into modules/vars/options.nix
  # itself. Removing the aspect's folder would leave none of these
  # dangling: the whole `sso` option, and every setting under it, comes
  # from there alone.
  core-sso-options-self-contained =
    let
      names = map (o: o.name) (
        lib.filter (o: o.name == "sso" || lib.hasPrefix "sso." o.name) optionsModel.docs
      );
      expected = [
        "sso"
        "sso.clients"
        "sso.enable"
        "sso.provider"
        "sso.requireMfa"
      ];
    in
    pkgs.runCommand "core-sso-options-self-contained" { } (
      if names == expected then
        "touch $out"
      else
        throw "sso's settings are ${builtins.toJSON names}, expected exactly ${builtins.toJSON expected}: modules/core/sso/options.nix should be the only place declaring sso.* (docs/architecture-direction.md, \"One folder per feature\")"
    );

  # The GitOps engine is self-contained too (docs/architecture-direction.md,
  # "One folder per feature"): every gitops.* setting vars.nix sees is
  # declared in modules/k8s/backends/gitops/options.nix (imported by
  # modules/vars/options.nix), not scattered into modules/vars/options.nix
  # itself. Removing the aspect's folder would leave none of these
  # dangling: the whole `gitops` option, and every setting under it, comes
  # from there alone.
  gitops-options-self-contained =
    let
      names = map (o: o.name) (
        lib.filter (o: o.name == "gitops" || lib.hasPrefix "gitops." o.name) optionsModel.docs
      );
      expected = [
        "gitops"
        "gitops.enable"
        "gitops.engine"
        "gitops.ui"
        "gitops.ui.enable"
        "gitops.ui.exposure"
        "gitops.ui.vpnGroups"
      ];
    in
    pkgs.runCommand "gitops-options-self-contained" { } (
      if names == expected then
        "touch $out"
      else
        throw "gitops's settings are ${builtins.toJSON names}, expected exactly ${builtins.toJSON expected}: modules/k8s/backends/gitops/options.nix should be the only place declaring gitops.* (docs/architecture-direction.md, \"One folder per feature\")"
    );

  # The network stack is self-contained too (docs/architecture-direction.md,
  # "One folder per feature"): every network.* setting vars.nix sees is
  # declared in modules/k8s/backends/network/options.nix (imported by
  # modules/vars/options.nix), not scattered into modules/vars/options.nix
  # itself. Removing the aspect's folder would leave none of these
  # dangling: the whole `network` option, and every setting under it,
  # comes from there alone.
  network-options-self-contained =
    let
      names = map (o: o.name) (
        lib.filter (o: o.name == "network" || lib.hasPrefix "network." o.name) optionsModel.docs
      );
      expected = [
        "network"
        "network.stack"
      ];
    in
    pkgs.runCommand "network-options-self-contained" { } (
      if names == expected then
        "touch $out"
      else
        throw "network's settings are ${builtins.toJSON names}, expected exactly ${builtins.toJSON expected}: modules/k8s/backends/network/options.nix should be the only place declaring network.* (docs/architecture-direction.md, \"One folder per feature\")"
    );

  # The VPN is self-contained too (docs/architecture-direction.md, "One
  # folder per feature"): every vpn.* setting vars.nix sees is declared in
  # modules/core/vpn/options.nix (imported by modules/vars/options.nix),
  # not scattered into modules/vars/options.nix itself. wireguardUsers
  # stays there on purpose (the VPN's peers, not its placement:
  # modules/core/vpn/options.nix's own header).
  core-vpn-options-self-contained =
    let
      names = map (o: o.name) (
        lib.filter (o: o.name == "vpn" || lib.hasPrefix "vpn." o.name) optionsModel.docs
      );
      expected = [
        "vpn"
        "vpn.address"
        "vpn.enable"
        "vpn.groups"
        "vpn.node"
        "vpn.subnet"
      ];
    in
    pkgs.runCommand "core-vpn-options-self-contained" { } (
      if names == expected then
        "touch $out"
      else
        throw "vpn's settings are ${builtins.toJSON names}, expected exactly ${builtins.toJSON expected}: modules/core/vpn/options.nix should be the only place declaring vpn.* (docs/architecture-direction.md, \"One folder per feature\")"
    );

  # Monitoring is self-contained too (docs/architecture-direction.md, "One
  # folder per feature"): every monitoring.* setting vars.nix sees is
  # declared in modules/core/monitoring/options.nix (imported by
  # modules/vars/options.nix), not scattered into modules/vars/options.nix
  # itself. Removing the aspect's folder would leave none of these
  # dangling: the whole `monitoring` option, and every setting under it,
  # comes from there alone.
  # Backups are self-contained too (docs/architecture-direction.md, "One
  # folder per feature"): every backups.* setting vars.nix sees is declared
  # in modules/core/backups/options.nix (imported by
  # modules/vars/options.nix), not scattered into modules/vars/options.nix
  # itself. cleanup.volumes and cleanup.backups stay there on purpose (what
  # a removed app leaves behind, not this aspect's placement:
  # modules/core/backups/options.nix's own header).
  backups-options-self-contained =
    let
      names = map (o: o.name) (
        lib.filter (o: o.name == "backups" || lib.hasPrefix "backups." o.name) optionsModel.docs
      );
      expected = [
        "backups"
        "backups.appendOnly"
        "backups.apps"
        "backups.apps.enable"
        "backups.apps.retain"
        "backups.apps.retain.daily"
        "backups.apps.retain.monthly"
        "backups.apps.retain.weekly"
        "backups.apps.retain.within"
        "backups.apps.schedule"
        "backups.apps.volumes"
        "backups.dumpSchedule"
        "backups.enable"
        "backups.etcd"
        "backups.etcd.enable"
        "backups.etcd.retain"
        "backups.etcd.schedule"
        "backups.immutable"
        "backups.immutable.days"
        "backups.maintenance"
        "backups.maintenance.schedule"
        "backups.offsite"
        "backups.offsite.enable"
        "backups.offsite.s3Endpoint"
        "backups.offsite.schedule"
        "backups.offsite.target"
        "backups.retain"
        "backups.s3Endpoint"
        "backups.schedule"
        "backups.target"
      ];
    in
    pkgs.runCommand "backups-options-self-contained" { } (
      if names == expected then
        "touch $out"
      else
        throw "backups's settings are ${builtins.toJSON names}, expected exactly ${builtins.toJSON expected}: modules/core/backups/options.nix should be the only place declaring backups.* (docs/architecture-direction.md, \"One folder per feature\")"
    );

  # Storage is self-contained too (docs/architecture-direction.md, "One
  # folder per feature"): every storage.* setting vars.nix sees is
  # declared in modules/core/storage/options.nix (imported by
  # modules/vars/options.nix), not scattered into modules/vars/options.nix
  # itself.
  storage-options-self-contained =
    let
      names = map (o: o.name) (
        lib.filter (o: o.name == "storage" || lib.hasPrefix "storage." o.name) optionsModel.docs
      );
      expected = [
        "storage"
        "storage.enable"
        "storage.longhorn"
        "storage.longhorn.autoUpdate"
        "storage.longhorn.ui"
        "storage.longhorn.ui.enable"
        "storage.longhorn.ui.exposure"
        "storage.longhorn.ui.login"
        "storage.longhorn.ui.vpnGroups"
      ];
    in
    pkgs.runCommand "storage-options-self-contained" { } (
      if names == expected then
        "touch $out"
      else
        throw "storage's settings are ${builtins.toJSON names}, expected exactly ${builtins.toJSON expected}: modules/core/storage/options.nix should be the only place declaring storage.* (docs/architecture-direction.md, \"One folder per feature\")"
    );

  monitoring-options-self-contained =
    let
      names = map (o: o.name) (
        lib.filter (o: o.name == "monitoring" || lib.hasPrefix "monitoring." o.name) optionsModel.docs
      );
      expected = [
        "monitoring"
        "monitoring.alertmanager.ui"
        "monitoring.alertmanager.ui.enable"
        "monitoring.alertmanager.ui.exposure"
        "monitoring.alertmanager.ui.login"
        "monitoring.alertmanager.ui.vpnGroups"
        "monitoring.alerts"
        "monitoring.alerts.deadMansSwitch"
        "monitoring.alerts.deadMansSwitch.enable"
        "monitoring.alerts.discord"
        "monitoring.alerts.discord.enable"
        "monitoring.alerts.email"
        "monitoring.alerts.email.enable"
        "monitoring.alerts.email.from"
        "monitoring.alerts.email.smarthost"
        "monitoring.alerts.email.to"
        "monitoring.alerts.email.username"
        "monitoring.alerts.ntfy"
        "monitoring.alerts.ntfy.enable"
        "monitoring.alerts.telegram"
        "monitoring.alerts.telegram.chatId"
        "monitoring.alerts.telegram.enable"
        "monitoring.alerts.webhook"
        "monitoring.alerts.webhook.enable"
        "monitoring.enable"
        "monitoring.flavor"
        "monitoring.node"
        "monitoring.prometheus.ui"
        "monitoring.prometheus.ui.enable"
        "monitoring.prometheus.ui.exposure"
        "monitoring.prometheus.ui.login"
        "monitoring.prometheus.ui.vpnGroups"
        "monitoring.retention"
        "monitoring.storage"
      ];
    in
    pkgs.runCommand "monitoring-options-self-contained" { } (
      if names == expected then
        "touch $out"
      else
        throw "monitoring's settings are ${builtins.toJSON names}, expected exactly ${builtins.toJSON expected}: modules/core/monitoring/options.nix should be the only place declaring monitoring.* (docs/architecture-direction.md, \"One folder per feature\")"
    );
}
