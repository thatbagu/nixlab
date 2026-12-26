# Caddy's tier (docs/catalog-entries.md, "Core provider tiers"): the gateway's
# core on this runtime (native, vars.nix kubernetes.enable = false) - the
# same "exactly one core" rule as every other layer, but per runtime
# (tests/unit/core-gateway.nix): Traefik is the Kubernetes side's core
# (../providers/traefik/meta.nix). Not a `providers/` folder (unlike
# Traefik's and Cilium's): Caddy is the only native implementation, never
# selectable, so it has no card of its own on the website's Apps page
# (../default.nix already documents Caddy there, under Traefik's and
# Cilium's own descriptions) - this file exists only so the tier is data,
# read by the test, not a name hardcoded there.
{ lib }:

{
  tier = "core";
}
