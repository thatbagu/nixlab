# Example app. Copy it to apps/<name>.nix (no leading "_"), adjust, commit and
# push: CI renders it and Argo CD deploys it. Or scaffold one with
#   nixlab new-app <name> <image> <port>
#
# This one runs Uptime Kuma at https://status.<your domain>, reachable from the
# LAN (and over the VPN for peers allowed to reach the LAN). Pi-hole gets the
# DNS name automatically; the certificate comes from cert-manager.
#
# nixlab.webApp covers the common case (one container, a port, volumes). For
# anything else write the resources yourself or use a Helm chart, see
# docs/adding-charts.md.
# One machine without Kubernetes? Start from _example-native.nix instead.
{ nixlab, ... }:

nixlab.webApp {
  name = "uptime-kuma";
  image = "docker.io/louislam/uptime-kuma:2.5.13@sha256:d4cc60d8f4f2b103425ae4206ddbb2f2cc8f01b3280c7b9f9b4f1a5dc9eb279e";
  port = 3001;
  host = "status.${nixlab.vars.domain}";

  # Longhorn volume mounted at /app/data (backed up with everything else).
  storage."/app/data" = "2Gi";

  env.TZ = "UTC";
}
