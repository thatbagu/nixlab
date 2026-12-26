<!-- Generated from flake.lock, pins/default.nix and the catalog's own
     meta.homepage by lib/build/credits-page.nix: don't edit by hand.
     Regenerate: nix run .#fix -->
# Credits

The open-source projects nixlab is built on, and runs for you: generated
from what it actually pins (flake.lock, pins/default.nix) and the App
Catalog's own homepages.

## Foundations

nixlab itself: its flake inputs.

| Project | Repository |
|---|---|
| `comin` | <https://github.com/nlewo/comin> |
| `disko` | <https://github.com/nix-community/disko> |
| `impermanence` | <https://github.com/nix-community/impermanence> |
| `nixidy` | <https://github.com/arnarg/nixidy> |
| `nixpkgs` | <https://github.com/nixos/nixpkgs> |
| `sops-nix` | <https://github.com/mic92/sops-nix> |


## Platform

What the platform layers (Kubernetes, GitOps, the gateway, DNS, storage,
monitoring, backups, ...) run, not already credited below as a catalog
app.

| Project | Repository |
|---|---|
| `adguardhome` | <https://hub.docker.com/r/adguard/adguardhome> |
| `alpine` | <https://hub.docker.com/_/alpine> |
| `alpine-k8s` | <https://hub.docker.com/r/alpine/k8s> |
| `argo-cd` | <https://argoproj.github.io/argo-helm/> |
| `argoproj-argocd` | <https://quay.io/repository/argoproj/argocd> |
| `authelia` | <https://hub.docker.com/r/authelia/authelia> |
| `blocky` | <https://github.com/0xerr0r/blocky> |
| `caddy` | <https://hub.docker.com/_/caddy> |
| `cert-manager` | <https://charts.jetstack.io/> |
| `cilium` | <https://helm.cilium.io/> |
| `curlimages-curl` | <https://hub.docker.com/r/curlimages/curl> |
| `dex` | <https://github.com/dexidp/dex> |
| `docker-redis` | <https://ecr-public.aws.com/docker/library/redis> |
| `external-dns` | <https://registry.k8s.io/external-dns/external-dns> |
| `flux2` | <https://fluxcd-community.github.io/helm-charts> |
| `fluxcd-kustomize-controller` | <https://github.com/fluxcd/kustomize-controller> |
| `fluxcd-source-controller` | <https://github.com/fluxcd/source-controller> |
| `frrouting-frr` | <https://quay.io/repository/frrouting/frr> |
| `gateway-api` | <https://github.com/kubernetes-sigs/gateway-api> |
| `gatus` | <https://github.com/twin/gatus> |
| `gluetun` | <https://hub.docker.com/r/qmcgaw/gluetun> |
| `grafana` | <https://hub.docker.com/r/grafana/grafana> |
| `haproxy` | <https://hub.docker.com/_/haproxy> |
| `htpasswd` | <https://hub.docker.com/_/httpd> |
| `jetstack-cert-manager-cainjector` | <https://quay.io/repository/jetstack/cert-manager-cainjector> |
| `jetstack-cert-manager-controller` | <https://quay.io/repository/jetstack/cert-manager-controller> |
| `jetstack-cert-manager-startupapicheck` | <https://quay.io/repository/jetstack/cert-manager-startupapicheck> |
| `jetstack-cert-manager-webhook` | <https://quay.io/repository/jetstack/cert-manager-webhook> |
| `jkroepke-kube-webhook-certgen` | <https://github.com/jkroepke/kube-webhook-certgen> |
| `kanidm-server` | <https://hub.docker.com/r/kanidm/server> |
| `kanidm-tools` | <https://hub.docker.com/r/kanidm/tools> |
| `kiwigrid-k8s-sidecar` | <https://quay.io/repository/kiwigrid/k8s-sidecar> |
| `ksops` | <https://hub.docker.com/r/viaductoss/ksops> |
| `kube-prometheus-stack` | <https://prometheus-community.github.io/helm-charts/> |
| `kube-state-metrics` | <https://registry.k8s.io/kube-state-metrics/kube-state-metrics> |
| `longhorn` | <https://charts.longhorn.io/> |
| `longhornio-longhorn-manager` | <https://hub.docker.com/r/longhornio/longhorn-manager> |
| `longhornio-longhorn-share-manager` | <https://hub.docker.com/r/longhornio/longhorn-share-manager> |
| `longhornio-longhorn-ui` | <https://hub.docker.com/r/longhornio/longhorn-ui> |
| `metallb` | <https://metallb.github.io/metallb/> |
| `metallb-controller` | <https://quay.io/repository/metallb/controller> |
| `metallb-frr-k8s` | <https://quay.io/repository/metallb/frr-k8s> |
| `metallb-speaker` | <https://quay.io/repository/metallb/speaker> |
| `oauth2-proxy` | <https://quay.io/repository/oauth2-proxy/oauth2-proxy> |
| `pihole` | <https://hub.docker.com/r/pihole/pihole> |
| `prometheus` | <https://quay.io/repository/prometheus/prometheus> |
| `prometheus-alertmanager` | <https://quay.io/repository/prometheus/alertmanager> |
| `prometheus-alertmanager-v0-35-1-distroless` | <https://quay.io/repository/prometheus/alertmanager> |
| `prometheus-node-exporter-v1-13-1` | <https://quay.io/repository/prometheus/node-exporter> |
| `prometheus-node-exporter-v1-13-1-distroless` | <https://quay.io/repository/prometheus/node-exporter> |
| `prometheus-operator` | <https://quay.io/repository/prometheus-operator/prometheus-operator> |
| `prometheus-operator-prometheus-config-reloader` | <https://quay.io/repository/prometheus-operator/prometheus-config-reloader> |
| `prometheus-v3-17-0-distroless` | <https://quay.io/repository/prometheus/prometheus> |
| `rclone` | <https://hub.docker.com/r/rclone/rclone> |
| `sig-storage-snapshot-controller` | <https://registry.k8s.io/sig-storage/snapshot-controller> |
| `snapshot-controller` | <https://piraeus.io/helm-charts/> |
| `technitium-dns-server` | <https://hub.docker.com/r/technitium/dns-server> |
| `traefik` | <https://hub.docker.com/_/traefik> |
| `volsync` | <https://quay.io/repository/backube/volsync> |
| `wireguard` | <https://lscr.io/linuxserver/wireguard> |


## Catalog apps

The App Catalog's own apps ([App Catalog](./catalog.md)), by their own
homepage.

| App | Homepage |
|---|---|
| `audiobookshelf` | <https://www.audiobookshelf.org> |
| `forgejo` | <https://forgejo.org> |
| `home-assistant` | <https://www.home-assistant.io> |
| `immich` | <https://immich.app> |
| `jellyfin` | <https://jellyfin.org> |
| `navidrome` | <https://www.navidrome.org> |
| `nextcloud` | <https://nextcloud.com> |
| `signal-proxy` | <https://github.com/signalapp/Signal-TLS-Proxy> |
| `telegram-proxy` | <https://github.com/9seconds/mtg> |
| `uptime-kuma` | <https://github.com/louislam/uptime-kuma> |
| `vaultwarden` | <https://github.com/dani-garcia/vaultwarden> |


## Ideas and patterns

Not dependencies: ideas nixlab's own design draws on.

| Idea | What nixlab takes from it |
|---|---|
| [import-tree](https://github.com/vic/import-tree) | auto-importing every file into that evaluation, the pattern's own suggested library |
| [the dendritic pattern](https://github.com/mightyiam/dendritic) | one top-level module evaluation, where every file is a module: see docs/architecture-direction.md |

