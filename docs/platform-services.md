<!-- Generated from the platform services' own docs fields and
     lib/platform-services.nix by modules/k8s/platform/_page.nix: don't
     edit by hand.
     Regenerate: nix build .#checks.x86_64-linux.platform-services-reference -o result && cp result docs/platform-services.md -->
# Platform Services Reference

One row per platform service ([Platform Services](./services.md) has the prose; [App Catalog](./catalog.md) is the apps you turn on yourself).

| Service | What it does | Switch | Namespace | Images | Needs |
|---|---|---|---|---|---|
| adguard | The lab's DNS: AdGuard Home, network-wide ad blocking, your routes as records, declarative. | `dns.enable with dns.provider = "adguard"` | `adguard-system` | `adguardhome`, `htpasswd` |  |
| app-backups | Each app's own volumes, with restic, to S3: what carries data between runtimes. | `backups.apps.enable` | — | `volsync`, `sig-storage-snapshot-controller` |  |
| backups | Longhorn's volume backups, to S3 or NFS, nightly. | `backups.enable` | `longhorn-system` | `rclone` |  |
| blocky | The lab's DNS as Blocky (dns.provider = "blocky"): ad blocking, your routes as records, stateless. | `dns.enable with dns.provider = "blocky"` | `dns-system` | `blocky` |  |
| ca-page | Downloads the internal CA's certificate, at `https://ca.&lt;domain&gt;`, when it's in use. | `certManager.caPage.enable (only without cloudflare.enable)` | `ca` | — |  |
| cert-manager | Certificates for every route: Let's Encrypt (DNS-01), or the internal CA. | `certManager.enable` | `dns-system` | `jetstack-cert-manager-cainjector`, `jetstack-cert-manager-controller`, `jetstack-cert-manager-startupapicheck`, `jetstack-cert-manager-webhook` |  |
| ddns | Keeps Cloudflare's DNS records at your public IP, for public apps and the VPN's endpoint. | `cloudflare.enable && cloudflare.ddns.enable` | `dns-system` | `curl-jq` |  |
| edge | The edge proxy: SNI routing in front of the gateway (and catalog apps that need raw TCP, such as the Telegram proxy), by raw TCP. | `edge.enable` | `gateway-system` | `haproxy` |  |
| externaldns | Publishes routed names to Pi-hole and Cloudflare at the address Kubernetes gives the gateway. | `dns.enable with dns.provider = "pihole" (to Pi-hole), cloudflare.enable (to Cloudflare)` | `dns-system` | `external-dns` |  |
| gateway | Routes, certificates and who can reach each app: Traefik, or Cilium's gateway. | `ingress.enable` | `gateway-system` | `traefik` |  |
| longhorn | Replicated storage for every volume: a node dies, the volume is still there. | `longhorn.enable` | `longhorn-system` | `longhornio-longhorn-manager`, `longhornio-longhorn-share-manager`, `longhornio-longhorn-ui` |  |
| metallb | Gives services (the gateway, Pi-hole, the VPN) a fixed LAN address, announced by L2. | `metallb.enable` | `metallb-system` | `frrouting-frr`, `metallb-controller`, `metallb-frr-k8s`, `metallb-speaker` |  |
| monitoring | Prometheus and Alertmanager on Kubernetes: the light flavor, or full (with Grafana). | `monitoring.enable` | `monitoring` | `grafana`, `jkroepke-kube-webhook-certgen`, `kiwigrid-k8s-sidecar`, `kube-state-metrics`, `prometheus`, `prometheus-alertmanager`, `prometheus-alertmanager-v0-35-1-distroless`, `prometheus-node-exporter-v1-13-1`, `prometheus-node-exporter-v1-13-1-distroless`, `prometheus-operator`, `prometheus-operator-prometheus-config-reloader`, `prometheus-v3-17-0-distroless` |  |
| pihole | The lab's DNS: Pi-hole, network-wide ad blocking, your routes as records. | `dns.enable with dns.provider = "pihole" (the default)` | `pihole-system` | `pihole`, `curlimages-curl` |  |
| secrets | Secrets as data: generated or your own values, delivered as Kubernetes Secrets. | always on (with Kubernetes) | — | — |  |
| technitium | The lab's DNS: Technitium DNS Server, network-wide ad blocking, your routes as records, configured through its own API. | `dns.enable with dns.provider = "technitium"` | `technitium-system` | `technitium-dns-server` |  |
| vpn | WireGuard: your own VPN, per-user and per-group access, and single sign-on's Dex. | `vpn.enable` | `wireguard-system` | `wireguard` |  |
| web-uis | Routes Argo CD's, Longhorn's, Prometheus' and Alertmanager's own web UIs, behind a login. | always on (with Kubernetes) | — | — |  |
