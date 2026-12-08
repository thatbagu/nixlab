# Every container image nixlab runs itself, in one place: each by tag and
# digest, so a render never changes by itself. Renovate updates these
# (nixlab's preset: "registry/repository:tag@sha256:..." strings), and so does
# `nix run .#update`. The Helm charts' own images come with their chart
# (pins/charts/). Read them as nixlab.images.<name> (lib/images.nix), or
# nixlab.imageParts for Helm values that want registry, repository and tag.
{
  # The init containers' shell (the VPN pod, NixOS images' CA).
  alpine = "docker.io/library/alpine:3.25@sha256:69447917796609cfd4bc55d0e4989e311549510ca3c5ee4eb768e25dce5f78bc";
  # The VPN pod: Caddy (VPN-only apps, single sign-on), Dex, WireGuard.
  caddy = "docker.io/library/caddy:2.11.9-alpine@sha256:003a97808e781aa9f7e75cc2f43d34d461099031faf5e20faefb9f61126836f0";
  dex = "ghcr.io/dexidp/dex:v2.46.1@sha256:65b72ca0f4b0bf6d4ada84ec21da8851782563404ac7b8f926923d27ceced9ab";
  wireguard = "lscr.io/linuxserver/wireguard:1.0.20260223-r0-ls128@sha256:b677c3f46d524921c8a7c91873479eb7bab190d098fddbbd887ce333ec078c90";
  # The gateway (Traefik, over its chart's default) and the edge proxy.
  traefik = "docker.io/library/traefik:v3.8.1@sha256:e7db1d52872c35deece0a5094549bd49ff8f63f940b88b92b9fc6a48a80c729a";
  haproxy = "docker.io/library/haproxy:3.5-alpine@sha256:c49207cb4cfd729de86c94eeca864d1fcf3982ad3ca4eebd31dff6f81443b800";
  # Pi-hole (over its chart's default).
  pihole = "docker.io/pihole/pihole:2025.11.1@sha256:91dc91ddd413bf461c283204558f8f21839851e9824799075a7ceff7c77eea40";
  # Argo CD's plugin that decrypts the Secrets (SOPS).
  ksops = "docker.io/viaductoss/ksops:v4.5.1@sha256:4def9fdd4e2f850265740ebe9592c5455d19b76891e88e602df8b52d74b95334";
  # DDNS (Cloudflare), off-site backup copies, the status page, the login
  # in front of apps (auth = true).
  curl-jq = "docker.io/badouralix/curl-jq:latest@sha256:7f3c18b2a7d72e8f6f89d5395f171d37a83d6015b6de718e5f4c5396305981b7";
  rclone = "docker.io/rclone/rclone:1.76.0@sha256:7cbeec24a44f206067597c0368be4de90ae19a64d5113c7d1938bd737a81e466";
  gatus = "ghcr.io/twin/gatus:v5.38.0@sha256:085ed63da963728965d00a3c78aa6167e3bf135218485b893201758e079e8415";
  oauth2-proxy = "quay.io/oauth2-proxy/oauth2-proxy:v7.15.6@sha256:c3415e8660af553f5e18f5d90db050614c02493c0ac6260ac59442f6d9b12048";
  # The runtime switch's restic (lib/apps/handover.nix): VolSync's image, the
  # same as its chart's (pins/charts/backube/volsync: keep them together).
  volsync = "quay.io/backube/volsync:0.17.0@sha256:bbc884d4fa108534260025bf1255a1010ebb6bb8dac9ba4f4a77f437ca7f8fbd";
  # The app helpers: nixlab.database's PostgreSQL, webApp's VPN sidecar.
  postgres = "docker.io/library/postgres:17.12-alpine@sha256:f9cf3e1f0066f0eb0c48707d864f0ac5941e9ff454a072077d97a4d278d07d73";
  gluetun = "docker.io/qmcgaw/gluetun:v3.41.3@sha256:fa19cc76b2af13d57a8d3dc3066f2ada061b1c761b8aecf989b3877c0486e027";
  # Catalog apps: the Signal proxy (nginx) and the Telegram proxy (mtg).
  nginx = "docker.io/library/nginx:1.31.10-alpine@sha256:7fc0fb4af7bf006aeb31aea88069976060f8f0a0a86b667126742cc17f4e31ae";
  mtg = "ghcr.io/9seconds/mtg:2@sha256:9553495b5216cbe6b238e88ce8a3d43ef582e4dc45fcdd7a14d54497500f5d4f";
  # Catalog apps' Kubernetes sides: their official images. Uptime Kuma's
  # slim one: like its NixOS package, no embedded MariaDB or Chromium.
  vaultwarden = "docker.io/vaultwarden/server:1.37.5@sha256:4fe17f415f90087377d37c755e0ea3cf189dcc6794e49cdd2a9adbb4937d9e1f";
  uptime-kuma = "docker.io/louislam/uptime-kuma:2.5.13-slim@sha256:4028be66c425621731407e992343d486f7b74e4e28956de032ce85552285beaa";
}
