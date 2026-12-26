# What's pinned (nixlab's lib/pins.nix says how): images by tag and
# digest, Helm charts and releases by version. You, Renovate and `nix
# run .#update` change it; `nix run .#fix` then writes what follows from
# it (pins/lock.json: the hashes) and this file again in its one layout
# (sorted, one setting a line). Comments don't stay: say why where a pin
# is used.
{
  charts = {
    "argoproj/argo-cd" = {
      repo = "https://argoproj.github.io/argo-helm/";
      version = "10.20.14";
    };
    "backube/volsync" = {
      repo = "https://backube.github.io/helm-charts/";
      version = "0.17.0";
    };
    "cilium/cilium" = {
      repo = "https://helm.cilium.io/";
      version = "1.20.6";
    };
    "external-dns/external-dns" = {
      repo = "https://kubernetes-sigs.github.io/external-dns/";
      version = "1.24.0";
    };
    "fluxcd-community/flux2" = {
      repo = "https://fluxcd-community.github.io/helm-charts";
      version = "2.20.0";
    };
    "forgejo-helm/forgejo" = {
      repo = "oci://code.forgejo.org/forgejo-helm";
      version = "17.3.5";
    };
    "immich-app/immich" = {
      repo = "oci://ghcr.io/immich-app/immich-charts";
      version = "0.14.0";
    };
    "jetstack/cert-manager" = {
      repo = "https://charts.jetstack.io/";
      version = "v1.22.0";
    };
    "longhorn/longhorn" = {
      repo = "https://charts.longhorn.io/";
      version = "1.13.1";
    };
    "metallb/metallb" = {
      repo = "https://metallb.github.io/metallb/";
      version = "0.16.2";
    };
    "mojo2600/pihole" = {
      repo = "https://mojo2600.github.io/pihole-kubernetes/";
      version = "2.39.0";
    };
    "nextcloud/nextcloud" = {
      repo = "https://nextcloud.github.io/helm/";
      version = "9.4.7";
    };
    "piraeus/snapshot-controller" = {
      repo = "https://piraeus.io/helm-charts/";
      version = "5.4.1";
    };
    "prometheus-community/kube-prometheus-stack" = {
      repo = "https://prometheus-community.github.io/helm-charts/";
      version = "96.10.0";
    };
    "prometheus-community/prometheus" = {
      repo = "https://prometheus-community.github.io/helm-charts/";
      version = "31.3.1";
    };
    "traefik/traefik" = {
      repo = "https://traefik.github.io/charts/";
      version = "43.4.0";
    };
  };
  icons = {
    commit = "a3b1928ca23eb004d33577c7473474aeb0d58bef";
    names = [
      "adguard-home"
      "argo-cd"
      "audiobookshelf"
      "authelia"
      "backrest"
      "blocky"
      "cert-manager"
      "cilium"
      "cloudflare"
      "coreos"
      "flux-cd"
      "forgejo"
      "grafana"
      "haproxy"
      "home-assistant"
      "immich"
      "jellyfin"
      "kanidm"
      "kubernetes"
      "longhorn"
      "metallb"
      "navidrome"
      "nextcloud"
      "pi-hole"
      "rclone"
      "signal"
      "step-ca"
      "technitium"
      "telegram"
      "traefik"
      "uptime-kuma"
      "vaultwarden"
      "wireguard"
    ];
    repo = "homarr-labs/dashboard-icons";
  };
  images = {
    adguardhome = "docker.io/adguard/adguardhome:v1.0.3@sha256:3b4649c9b1488ba0f4aca57c9a054bf70af1d712d34accd061c7d6fb7e450eb5";
    alpine = "docker.io/library/alpine:3.25@sha256:deacde40308b959536d03736c06b3d40e090189155a25fe244ec5c606cf9dc2e";
    alpine-k8s = "docker.io/alpine/k8s:1.36.2@sha256:44ef4942e171939b9c665a4a84beb80e2dcdb9a24330d4651cfdfd2e9deecc47";
    argoproj-argocd = {
      from = "chart:argoproj/argo-cd";
      ref = "quay.io/argoproj/argocd:v3.6.7@sha256:a7a33ec4006a976e962585ba7333777e5c065ba92e7860b4d5f8a91f6e826910";
    };
    audiobookshelf = "ghcr.io/advplyr/audiobookshelf:3.0.1@sha256:75bb72d40f0bc36791f24c3a1aef95cd4ddab3e1e39ad5eab9ea4fca91a9ef69";
    authelia = "docker.io/authelia/authelia:4.39.28@sha256:bd97cff4fcbf715b5ff1f9ae286afbe6033afce385302520b0368122d43a6f54";
    blocky = "ghcr.io/0xerr0r/blocky:v0.39.0@sha256:2cf3aef8dded3d5d834685641ed87858abdca5057d54e138a397a67897bfbdd2";
    caddy = "docker.io/library/caddy:2.11.9-alpine@sha256:003a97808e781aa9f7e75cc2f43d34d461099031faf5e20faefb9f61126836f0";
    curl-jq = "docker.io/badouralix/curl-jq:latest@sha256:7f3c18b2a7d72e8f6f89d5395f171d37a83d6015b6de718e5f4c5396305981b7";
    curlimages-curl = {
      from = "chart:mojo2600/pihole";
      ref = "curlimages/curl@sha256:3fb7e13e5d179a845c97d78204f3f1064d1907037f26a3ebf91710571151fd93";
    };
    dex = "ghcr.io/dexidp/dex:v2.46.1@sha256:65b72ca0f4b0bf6d4ada84ec21da8851782563404ac7b8f926923d27ceced9ab";
    docker-redis = {
      from = "chart:argoproj/argo-cd";
      ref = "ecr-public.aws.com/docker/library/redis:8.6.4-alpine@sha256:2cc044fc5a07c9b701f8f1255a309ae9ad7856e694ac03513bf3648c01e40763";
    };
    external-dns = {
      from = "chart:external-dns/external-dns";
      ref = "registry.k8s.io/external-dns/external-dns:v0.24.0@sha256:a80a146d2540fa138565e404f0625157271071a06093021f27ae19d8316d10f9";
    };
    fluxcd-kustomize-controller = {
      from = "chart:fluxcd-community/flux2";
      ref = "ghcr.io/fluxcd/kustomize-controller:v1.10.1@sha256:37db29b25dae35b881a5e064acedb0cc954442da453a39eaa0eab7a90dbecc4e";
    };
    fluxcd-source-controller = {
      from = "chart:fluxcd-community/flux2";
      ref = "ghcr.io/fluxcd/source-controller:v1.10.1@sha256:611b6bca3eae95bcff471414d1fb14a4ab83d7f14e609cccef2bd389c121f37e";
    };
    forgejo = "code.forgejo.org/forgejo/forgejo:15.0.15-rootless@sha256:976f532ed1953db0464b45f7efacaf5a28da77b57cd2ce56fb5c00a4bc2d8507";
    frrouting-frr = {
      from = "chart:metallb/metallb";
      ref = "quay.io/frrouting/frr:10.6.2@sha256:89e5e1ec8b17c5dffaf57dbac58a29ebeb3731a84e5bc09dad1662adff2ba7f5";
    };
    gatus = "ghcr.io/twin/gatus:v5.38.0@sha256:085ed63da963728965d00a3c78aa6167e3bf135218485b893201758e079e8415";
    gluetun = "docker.io/qmcgaw/gluetun:v3.41.4@sha256:b395fc6795b153dbbbee49e30a44b3684dc111e924d4ccdf0b48d9c42a40a3f6";
    grafana = {
      from = "chart:prometheus-community/kube-prometheus-stack";
      ref = "docker.io/grafana/grafana:13.4.1-distroless@sha256:f7c88e29d25c4fa73c4fdce494830fa7141a7ade75d1afcb03df277590eddf4c";
    };
    haproxy = "docker.io/library/haproxy:3.5-alpine@sha256:41d4b184a81d499ecd2fbb5cd3e268a7c93d7c0a4398c26133e1efada4766cd4";
    home-assistant = "ghcr.io/home-assistant/home-assistant:2026.12.3@sha256:fa89e5dd48140095bf5294949a4c8fdf5fd1bcf25bd2ef5b94638a68a140bbae";
    htpasswd = "docker.io/library/httpd:2.4.72-alpine@sha256:5f1037c652aeef1cba075073b478cccb3427c3926acf939f838f3eba33425b34";
    immich = "ghcr.io/immich-app/immich-server:v4.0.1@sha256:f77527b0defb6cb2a031913d654664096258383d80888cae77c15661b9593907";
    immich-machine-learning = "ghcr.io/immich-app/immich-machine-learning:v2.7.5@sha256:a2501141440f10516d329fdfba2c68082e19eb9ba6016c061ac80d23beadf7f3";
    immich-postgres = {
      major = false;
      ref = "ghcr.io/immich-app/postgres:14-vectorchord0.4.3-pgvectors0.2.0@sha256:bcf63357191b76a916ae5eb93464d65c07511da41e3bf7a8416db519b40b1c23";
    };
    jellyfin = "docker.io/jellyfin/jellyfin:12.4@sha256:fea863d0cd9ec445985d9c75fc6ed64e38a1d2766cf0c250a33d553f4fc1b771";
    jetstack-cert-manager-cainjector = {
      from = "chart:jetstack/cert-manager";
      ref = "quay.io/jetstack/cert-manager-cainjector:v1.22.0@sha256:bdadc8b553f396f148ad62586b573f8faf47a1e4fc4891114374e1ac387aa7ca";
    };
    jetstack-cert-manager-controller = {
      from = "chart:jetstack/cert-manager";
      ref = "quay.io/jetstack/cert-manager-controller:v1.22.0@sha256:cf1702d844d598bb53e8a4dd4effe4f841b3794859283f82fb8f450dd0e46802";
    };
    jetstack-cert-manager-startupapicheck = {
      from = "chart:jetstack/cert-manager";
      ref = "quay.io/jetstack/cert-manager-startupapicheck:v1.22.0@sha256:311055fc234654f6a1fa2d2ab3056e4e50c78bd5bad8874122da53ff19cb151b";
    };
    jetstack-cert-manager-webhook = {
      from = "chart:jetstack/cert-manager";
      ref = "quay.io/jetstack/cert-manager-webhook:v1.22.0@sha256:22153db422d5069ee492b77d62891e4b8b9ab9dd11f18eaee0ff24d4af89ee5b";
    };
    jkroepke-kube-webhook-certgen = {
      from = "chart:prometheus-community/kube-prometheus-stack";
      ref = "ghcr.io/jkroepke/kube-webhook-certgen:1.11.4@sha256:47ee819f8729d47e80fb1b030e1e28e751b78e77422192bbc929dc87ab01136d";
    };
    kanidm-server = "docker.io/kanidm/server:1.12.4@sha256:d806c9b1ed39ee066b4128afc09d9b5ede5dd815e6b9ee272aef44f21976677f";
    kanidm-tools = "docker.io/kanidm/tools:1.12.4@sha256:230db50c0567e77b4c2258e1a8e9e98d6e5dacf38e0759003056754074bf0bfa";
    kiwigrid-k8s-sidecar = {
      from = "chart:prometheus-community/kube-prometheus-stack";
      ref = "quay.io/kiwigrid/k8s-sidecar:2.19.0@sha256:5d45a588f541d2bd6c1009c790f3e8c26d50c50a97c34ac4aac22cb66cce8d73";
    };
    ksops = "docker.io/viaductoss/ksops:v4.5.1@sha256:4def9fdd4e2f850265740ebe9592c5455d19b76891e88e602df8b52d74b95334";
    kube-state-metrics = {
      from = "chart:prometheus-community/kube-prometheus-stack";
      ref = "registry.k8s.io/kube-state-metrics/kube-state-metrics:v2.21.0@sha256:f087de8d12aa88c73469aaec9e72371c299bab95ee662144ba7a31ce848b0b47";
    };
    longhornio-longhorn-manager = {
      byDigest = false;
      from = "chart:longhorn/longhorn";
      ref = "docker.io/longhornio/longhorn-manager";
      why = "longhorn-manager compares its pods' image with its --manager-image tag";
    };
    longhornio-longhorn-share-manager = {
      from = "chart:longhorn/longhorn";
      ref = "docker.io/longhornio/longhorn-share-manager:v1.13.1@sha256:54a09fa3b02e19e6307ac2aaf7f6f03bd6b7ed0924efd45b8b2c7be72290ecba";
    };
    longhornio-longhorn-ui = {
      from = "chart:longhorn/longhorn";
      ref = "docker.io/longhornio/longhorn-ui:v1.13.1@sha256:9fd7f90c9fbd2720b7ca8787833a10199271edae51b2cb4c8efd8e45daa87c97";
    };
    metallb-controller = {
      from = "chart:metallb/metallb";
      ref = "quay.io/metallb/controller:v0.16.2@sha256:34a6f107f29c4fc6e9d084a7f3bdb781aae7b5ee2b534195a2775ab68c09c503";
    };
    metallb-frr-k8s = {
      from = "chart:metallb/metallb";
      ref = "quay.io/metallb/frr-k8s:v0.0.27@sha256:de862b74a3a314eb76c8fb4cabc9d2c55cca51002cd022704c32df717f9366b7";
    };
    metallb-speaker = {
      from = "chart:metallb/metallb";
      ref = "quay.io/metallb/speaker:v0.16.2@sha256:01666518b091a6651d68891c802db84b2219495d7e0e41c2e61c46f9976be231";
    };
    mtg = "ghcr.io/9seconds/mtg:2@sha256:9553495b5216cbe6b238e88ce8a3d43ef582e4dc45fcdd7a14d54497500f5d4f";
    navidrome = "docker.io/deluan/navidrome:0.66.0@sha256:3df0fca81d2b81d3ccff31ab654dff091f87925aaf88ff1724fc4a6baed2e04f";
    nextcloud = "docker.io/library/nextcloud:33.0.12-apache@sha256:f83a5793c5c79a96114730f31cf7f98ce4b5f6b4748ee3f321b29e59a89cbf85";
    nginx = "docker.io/library/nginx:1.31.11-alpine@sha256:25a0ee122bb000ec1286aa01f6dd34c8e01fb1a2c730e723398c513093cdc2c8";
    oauth2-proxy = "quay.io/oauth2-proxy/oauth2-proxy:v7.15.6@sha256:c3415e8660af553f5e18f5d90db050614c02493c0ac6260ac59442f6d9b12048";
    pihole = "docker.io/pihole/pihole:2026.12.0@sha256:dfc42061ef48df869b8ac128ff7a5d4af021d113419ac1458995f100f870d026";
    postgres = {
      major = false;
      ref = "docker.io/library/postgres:17.12-alpine@sha256:84962f84a57fd2e6333de040999ad81cb6497e10bbf428579955fec06c5db325";
    };
    prometheus = {
      from = "chart:prometheus-community/prometheus";
      ref = "quay.io/prometheus/prometheus:v3.17.0@sha256:6f3b8b7ead4fb2d146b89503b5d244ee51dfa58316badee0fabbbca78c141438";
    };
    prometheus-alertmanager = {
      from = "chart:prometheus-community/prometheus";
      ref = "quay.io/prometheus/alertmanager:v0.35.1@sha256:03d4e362b9948eee910802ddac55f9175b320862a2de1fdef5206c3213875a09";
    };
    prometheus-alertmanager-v0-35-1-distroless = {
      from = "chart:prometheus-community/kube-prometheus-stack";
      ref = "quay.io/prometheus/alertmanager:v0.35.1-distroless@sha256:5d57a25a99ac084a36319709404298a93cfe6f04b676724828457059aeb82983";
    };
    prometheus-node-exporter-v1-13-1 = {
      from = "chart:prometheus-community/prometheus";
      ref = "quay.io/prometheus/node-exporter:v1.13.1@sha256:011e2d12c5bff759b90804bda642664775d7b4b127bf5148539bb82d3f590bb7";
    };
    prometheus-node-exporter-v1-13-1-distroless = {
      from = "chart:prometheus-community/kube-prometheus-stack";
      ref = "quay.io/prometheus/node-exporter:v1.13.1-distroless@sha256:dbc46b5381ae47c5634a6ad16d7b4862191979b0ba4f4cfbdee85e5aa2fcd1e3";
    };
    prometheus-operator = {
      from = "chart:prometheus-community/kube-prometheus-stack";
      ref = "quay.io/prometheus-operator/prometheus-operator:v0.96.0@sha256:a723905fc35f36f63aad2cfbf2487d284fc0f5250ab64995581798a4750aabb0";
    };
    prometheus-operator-prometheus-config-reloader = {
      from = "chart:prometheus-community/prometheus";
      ref = "quay.io/prometheus-operator/prometheus-config-reloader:v0.96.0@sha256:02d6d5a3370df886addab82bc6c117c7b103899964e886d919a12bdd3a775a2d";
    };
    prometheus-v3-17-0-distroless = {
      from = "chart:prometheus-community/kube-prometheus-stack";
      ref = "quay.io/prometheus/prometheus:v3.17.0-distroless@sha256:733d21052814f68f8d65a336342f7f6e946a9c0575cf5a61da8a5f81dec9dba7";
    };
    rclone = "docker.io/rclone/rclone:1.76.1@sha256:62dae32d3bf7a5d665b6bdb184ae8a154f94a4ef3481de0172d9f25768166134";
    sig-storage-snapshot-controller = {
      from = "chart:piraeus/snapshot-controller";
      ref = "registry.k8s.io/sig-storage/snapshot-controller:v8.7.1@sha256:d3c3893704c86f0fe428a6429c705b7103a653bea151db0fc5ab0fdb25bb2290";
    };
    technitium-dns-server = "docker.io/technitium/dns-server:15.6.2@sha256:eb48ac5c135f4ab936b536f74f853d53e15ab39ef37fdbc9598a089b90d9f245";
    test-alpine = {
      from = "test";
      ref = "docker.io/library/alpine:3.22";
    };
    test-http-https-echo = {
      from = "test";
      ref = "docker.io/mendhak/http-https-echo:43";
    };
    test-whoami = {
      from = "test";
      ref = "docker.io/traefik/whoami:v1.11.0";
    };
    traefik = "docker.io/library/traefik:v3.8.3@sha256:1b619d8d1a5b81c0669c88bb131d09e8fbf578f5105e6d4bc516121ef7db0a09";
    uptime-kuma = "docker.io/louislam/uptime-kuma:2.5.13-slim@sha256:4028be66c425621731407e992343d486f7b74e4e28956de032ce85552285beaa";
    vaultwarden = "docker.io/vaultwarden/server:1.38.0@sha256:56a42f2a8c00a9cdc4ba9e4bcbbe752799d2fa602544b380aa487ca1013ff950";
    volsync = "quay.io/backube/volsync:0.17.0@sha256:bbc884d4fa108534260025bf1255a1010ebb6bb8dac9ba4f4a77f437ca7f8fbd";
    wireguard = "lscr.io/linuxserver/wireguard:1.0.20260223-r0-ls128@sha256:b677c3f46d524921c8a7c91873479eb7bab190d098fddbbd887ce333ec078c90";
  };
  releases = {
    gateway-api = {
      tags = "https://github.com/kubernetes-sigs/gateway-api";
      url =
        v: "https://github.com/kubernetes-sigs/gateway-api/releases/download/v${v}/standard-install.yaml";
      version = "1.7.1";
    };
  };
}
