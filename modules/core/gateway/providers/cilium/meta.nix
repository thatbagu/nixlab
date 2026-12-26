# Cilium's catalog-facing data (gateway.implementation = "cilium"): title,
# and for the website's Apps page and docs/catalog.md's "Built in" table
# (lib/build/catalog-site.nix). Its functional side (the GatewayClass, the
# lan Gateway) is ./default.nix, a plain function merged by
# modules/k8s/platform/core/gateway.nix's dispatcher (not touched here:
# see that file's header on why a straight `imports` split is the risk).
{ lib }:

{
  title = "Cilium";
  description = "Serves the Kubernetes Gateway API with its own eBPF-based gateway instead of Traefik.";
  homepage = "https://cilium.io/";
  # homarr-labs/dashboard-icons' svg/cilium.svg (pins/default.nix icons).
  icon = "cilium";
  # standard (docs/catalog-entries.md, "Core provider tiers"): Traefik is the
  # gateway's core provider on Kubernetes.
  tier = "standard";
}
