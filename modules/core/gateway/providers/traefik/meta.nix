# Traefik's catalog-facing data (gateway.implementation = "traefik", the
# default): title, and for the website's Apps page and docs/catalog.md's
# "Built in" table (lib/build/catalog-site.nix). Its functional side
# (the Gateway API install, the Helm release) is ./default.nix, a plain
# function merged by modules/k8s/platform/core/gateway.nix's dispatcher
# (not touched here: see that file's header on why a straight `imports`
# split is the risk).
{ lib }:

{
  title = "Traefik";
  description = "Serves the Kubernetes Gateway API: HTTPRoutes, certificates and the lan allow-list, as a middleware.";
  homepage = "https://traefik.io/traefik/";
  # homarr-labs/dashboard-icons' svg/traefik.svg (pins/default.nix icons).
  icon = "traefik";
  # core (docs/catalog-entries.md, "Core provider tiers"): gateway.implementation's
  # default, and the Kubernetes side of the gateway's core (Caddy is the
  # native side's, ../../caddy/meta.nix). A test checks exactly one per
  # runtime is core (tests/unit/core-gateway.nix).
  tier = "core";
}
