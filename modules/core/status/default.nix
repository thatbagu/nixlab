# The status page (statusPage.*), one interface for both runtimes: the core
# services' pattern (docs/architecture.md, "Core services behind one
# interface"). What the page monitors and how is decided here, once, from the
# evaluated settings and the render; each runtime only says where it finds
# the apps and how Gatus runs:
#   kubernetes.nix  Gatus as a webApp in the status namespace
#                   (modules/k8s/apps/status-page.nix), an app's monitor at
#                   its route's Service
#   native.nix      Gatus on the gateway's node, behind its Caddy
#                   (modules/nixos/native/gateway), an app's monitor at its
#                   node and port
#
# Every implementation provides (a test checks each does):
#   name       what it's called in messages
#   enable     { derived, userVars } -> whether Gatus runs
#   monitored  { derived, nixidy, userVars } -> the apps it monitors, in
#              any order: [{ app; host; namespace; target; }] (target:
#              host:port, where this runtime reaches the app; namespace: the
#              app's: its name, unless it sets `namespace`)
#   web        where Gatus listens: { port; address?; }
#
# How the page looks is decided here, not by a runtime, so the two can't
# drift: one group per namespace (the one grouping of apps both runtimes
# know, and yours: apps you put in one namespace are shown together), sorted by
# host (each monitor's name on the page, so it reads alphabetically), under
# the header "Status" (the title, in the browser's tab, names the lab).
#
# `for` puts the shared values together (the interface's other side: what
# both runtimes' Gatus is given):
#   enable, host, exposure, title
#                  whether it runs; where it's served (status.<domain>) and
#                  to whom (statusPage.exposure); the page's title
#   endpoints      [{ app; host; namespace; group; target; healthPath;
#                  url; }]: each monitored app, by host, in its namespace's
#                  group, checked at its health path (the app's
#                  `healthcheck`, "/" by default)
#   header         the page's header
#   gatus          Gatus' settings: web, ui (title, header), an endpoint per
#                  app, each checked every minute for a connection and a
#                  status < 400
# (No alerting: the page only shows. Alerts are monitoring's:
# modules/core/monitoring.)
{ lib }:

rec {
  implementations = {
    kubernetes = import ./kubernetes.nix { inherit lib; };
    native = import ./native.nix { inherit lib; };
  };
  interface = [
    "name"
    "enable"
    "monitored"
    "web"
  ];

  # Prose for docs generated from this interface later
  # (tests/unit/docs-fields.nix checks it has both).
  docs = {
    summary = "The status page (Gatus): every app monitored, decided once, on Kubernetes or natively.";
    switch = {
      kind = "downtime";
      how = "turning kubernetes.enable off needs every app native first (docs/choices.md, Kubernetes, or not); on, Gatus moves from the gateway's node to its own pod at the next deploy.";
      test = null;
    };
  };

  selected = derived: implementations.${if derived.kube then "kubernetes" else "native"};

  # The page itself, from the settings: where it's served and to whom.
  page = userVars: {
    host = "status.${userVars.domain}";
    inherit (userVars.statusPage) exposure;
    title = "${userVars.domain}: status";
  };

  # The page's look, the same on both runtimes: grouped by namespace, by host
  # (then app), under "Status".
  header = "Status";
  arrange =
    monitored:
    lib.sort (a: b: if a.host != b.host then a.host < b.host else a.app < b.app) (
      map (m: m // { group = m.namespace; }) monitored
    );

  # An app's monitor: a refused or timed-out connection has status 0, so
  # check it connected.
  gatusEndpoint = e: {
    name = e.host;
    inherit (e) url group;
    interval = "1m";
    conditions = [
      "[CONNECTED] == true"
      "[STATUS] < 400"
    ];
  };

  # The shared values, for the settings (derived: the evaluated settings'
  # _nixlab.derived; userVars: the typed settings) and the render (nixidy:
  # its evaluated config).
  for =
    {
      derived,
      nixidy,
      userVars,
    }:
    let
      impl = selected derived;
      healthchecks = nixidy.nixlab.healthchecks or { };
      endpoints = map (
        m:
        let
          healthPath = healthchecks.${m.app} or "/";
        in
        m
        // {
          inherit healthPath;
          url = "http://${m.target}${healthPath}";
        }
      ) (arrange (impl.monitored { inherit derived nixidy userVars; }));
      inherit (page userVars) host exposure title;
    in
    {
      inherit (impl) name web;
      inherit
        header
        endpoints
        host
        exposure
        title
        ;
      enable = impl.enable { inherit derived userVars; };
      gatus = {
        inherit (impl) web;
        ui = { inherit title header; };
        endpoints = map gatusEndpoint endpoints;
      };
    };
}
