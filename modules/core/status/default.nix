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
#   monitored  { derived, nixidy, userVars } -> the apps it monitors, in the
#              page's order: [{ app; host; group; target; }] (target:
#              host:port, where this runtime reaches the app; group: the
#              page's group, or null for none)
#   web        where Gatus listens: { port; address?; }
#   header     the page's header, or null for Gatus' own
#
# `for` puts the shared values together (the interface's other side: what
# both runtimes' Gatus is given):
#   enable, host, exposure, title
#                  whether it runs; where it's served (status.<domain>) and
#                  to whom (statusPage.exposure); the page's title
#   endpoints      [{ app; host; group; target; healthPath; url; }]: each
#                  monitored app, checked at its health path (the app's
#                  `healthcheck`, "/" by default)
#   gatus          Gatus' settings: web, ui, an endpoint per app, each
#                  checked every minute for a connection and a status < 400
# (No alerting: the page only shows. Alerts are monitoring's:
# modules/k8s/platform/core/monitoring-rules.nix, modules/nixos/native/
# monitoring.)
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
    "header"
  ];
  selected = derived: implementations.${if derived.kube then "kubernetes" else "native"};

  # The page itself, from the settings: where it's served and to whom.
  page = userVars: {
    host = "status.${userVars.domain}";
    inherit (userVars.statusPage) exposure;
    title = "${userVars.domain}: status";
  };

  # An app's monitor: a refused or timed-out connection has status 0, so
  # check it connected.
  gatusEndpoint =
    e:
    {
      name = e.host;
      inherit (e) url;
      interval = "1m";
      conditions = [
        "[CONNECTED] == true"
        "[STATUS] < 400"
      ];
    }
    // lib.optionalAttrs (e.group != null) { inherit (e) group; };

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
      ) (impl.monitored { inherit derived nixidy userVars; });
      inherit (page userVars) host exposure title;
    in
    {
      inherit (impl) name web header;
      inherit
        endpoints
        host
        exposure
        title
        ;
      enable = impl.enable { inherit derived userVars; };
      gatus = {
        inherit (impl) web;
        ui = {
          inherit title;
        }
        // lib.optionalAttrs (impl.header != null) { inherit (impl) header; };
        endpoints = map gatusEndpoint endpoints;
      };
    };
}
