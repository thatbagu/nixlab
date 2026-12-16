# Services

> **What you need to know as a user** is in [How It Works](./how-it-works.md). This page is how each platform service is set up. [Platform Services Reference](./platform-services.md) is the generated table: switch, namespace, images.

All services run as Kubernetes workloads, deployed by [Argo CD](https://argo-cd.readthedocs.io/) (or Flux, `gitops.engine`) from the manifests CI renders into `renderedBranch`. Each one is an Argo CD application that auto-syncs, self-heals and prunes (Longhorn waits for a safe moment: [Longhorn upgrades](#longhorn-upgrades)). Without Kubernetes (`kubernetes.enable = false`), see [Without Kubernetes](./without-kubernetes.md).

Service configuration lives in `modules/k8s/platform/` as [nixidy](https://nixidy.dev) modules. Most values are driven by `vars.nix`. Each Helm chart and every image nixlab runs itself is pinned in `pins/default.nix` (their hashes in `pins/lock.json`), and updated on its own (see [Updates](./updates.md)). See [Adding Apps](./adding-charts.md).

---

## [MetalLB](https://metallb.io/)

**Namespace:** `metallb-system`  
**Chart:** `metallb/metallb`  
**IP pool:** `vars.metallbPool`

MetalLB provides LoadBalancer-type Services on bare metal by assigning IPs from `vars.metallbPool` and responding to ARP requests on your LAN. Without it (`metallb.enable = false`, the default with `profile = "single"` or `network.stack = "cilium"`), k3s' own load balancer serves them on the nodes' addresses instead; with Cilium, Cilium's load balancer hands out the same addresses from `vars.metallbPool` (which it needs: Cilium on one machine is refused). With MetalLB or Cilium, nixlab's LoadBalancer Services get no NodePorts (`allocateLoadBalancerNodePorts: false`): neither needs them, and a NodePort answers on every node.

The pool is configured by the `metallb-config` app (an `IPAddressPool` + `L2Advertisement` pair), which syncs in wave 1 after MetalLB itself is healthy. MetalLB runs in L2 mode only; its FRR (BGP) sidecar is disabled.

Services that get a static IP from the pool:
- Pi-hole: `vars.piholeIp`
- WireGuard: `vars.wireguardIp`
- the gateway (Traefik): `vars.nginxIp`

---

## [Longhorn](https://longhorn.io/)

**Namespace:** `longhorn-system`  
**Chart:** `longhorn/longhorn`

Longhorn provides distributed block storage across all cluster nodes. It creates replicated `PersistentVolume` objects for stateful services (your apps' data, Pi-hole's, WireGuard's).

Every node has the Longhorn node label set at k3s startup:
```
--node-label=node.longhorn.io/create-default-disk=true
```

This tells Longhorn to use the node's default disk (under `/var/lib/longhorn/`) for replica storage. Longhorn data is persisted across reboots via the impermanence module (`/var/lib/longhorn` is bind-mounted from `/persist`).

Storage class name: `longhorn` (used by all PVC definitions in the cluster).

**When a node dies** (hangs or loses power, rather than shutting down), its volumes stay attached to it, so apps using them couldn't start anywhere else. nixlab sets Longhorn's [pod deletion policy when a node is down](https://longhorn.io/docs/latest/references/settings/#pod-deletion-policy-when-node-is-down) to `delete-both-statefulset-and-deployment-pod`: once Kubernetes marks the node down, Longhorn deletes those pods so they start on another node with their volume.

Backups (scheduled volume backups to S3 or NFS) are configured in `vars.nix`; see [Backups & Restore](./backups.md). They live in their own auto-synced `backups` app, so changing them doesn't wait for a Longhorn update.

Argo CD never syncs the `longhorn` app on its own (with Flux, its Kustomization is suspended): changes to it are applied by the master when that's safe, or by you (see below). The chart's uninstall Job is filtered out of the render, and PVCs/CRDs are never pruned. Turning Longhorn off leaves it in place: unlike other apps, it isn't removed with what it deployed.

### Longhorn upgrades

Longhorn upgrades go one minor version at a time (1.12 to 1.13, never 1.12 to 1.14), can't be undone, and shouldn't start while volumes are degraded or rebuilding. So a new Longhorn render (Renovate's chart bump, changed settings) isn't applied the moment it's pushed: with `longhorn.autoUpdate` (on by default), the primary master looks every 10 minutes (`nixlab-longhorn-update.timer`) and applies it only when:

- it's a patch release, the same version, or **exactly one minor version** up from the version running (Longhorn's own record of it); never a major version change or a downgrade;
- **every volume is healthy** (or detached), and no replica is rebuilding and no engine upgrade is running.

Otherwise it holds, and says why: `cat /var/lib/nixlab-longhorn-update/status` on the master, `journalctl -u nixlab-longhorn-update`, and after a day the `LonghornUpdateHeld` alert, whose `reason` tells you what to do:

| reason | what to do |
|---|---|
| `minor-skip` | the render is two or more minor versions ahead: bump the chart one minor version at a time (hold it in your `chartsDir` meanwhile), letting each one apply |
| `major` | read Longhorn's upgrade notes, then sync by hand |
| `downgrade` | put the chart back to the running version (or newer) |
| `volumes-degraded`, `rebuilding`, `engine-upgrade` | nothing: it applies once the volumes are healthy again |

It applies the render in git, at the revision the root `apps` object was synced to (the one it read the version from): with Argo CD a sync of the Application, as you'd press Sync; with Flux, the Kustomization resumed for one reconcile, then suspended again. It waits for the result: a failed sync raises `LonghornUpdateFailed` and isn't retried for the same render (sync it by hand once fixed, or push a new one).

With `longhorn.autoUpdate = false`, nothing applies Longhorn changes but you: the app shows OutOfSync until you press **Sync** in Argo CD (with Flux: `flux resume kustomization longhorn`, then `flux suspend kustomization longhorn`). The same rules hold: one minor version at a time, with healthy volumes.

```nix
# vars.nix
longhorn.autoUpdate = false;
```

On a fresh cluster, the master's bootstrap syncs Longhorn the first time itself, and checks it worked (synced, its objects there; with Flux, its manager running), retrying until it did.

---

## [Traefik](https://traefik.io/) (the gateway, Gateway API)

**Namespace:** `gateway-system`  
**Chart:** `traefik/traefik`  
**IP:** `vars.nginxIp`

All HTTP/S traffic for apps comes in through one [Gateway API](https://gateway-api.sigs.k8s.io/) `Gateway` (`gateway-system/nixlab`), implemented by Traefik. Apps attach `HTTPRoute`s to it (`nixlab.webApp` does this for you).

- **One HTTPS listener per host.** Every hostname an app routes is listed in `nixlab.gateway.hosts` (webApp adds its own), and the Gateway gets a listener for it, `https-<host with dots as dashes>`. cert-manager issues that listener's certificate (the Gateway is annotated with the cluster issuer), so a new app gets HTTPS with nothing else to configure.
- **Port 80 redirects to HTTPS**, except for HTTP-only LAN names (Pi-hole's `pihole.home`).
- **TLS passthrough**: hosts in `nixlab.gateway.passthroughHosts` get a TLS listener that hands the encrypted stream to a `TLSRoute`'s backend untouched (the Signal proxy presents its own certificate).
- **Plain Ingress objects** (class `traefik`, the default) keep working, for apps that haven't moved to routes; nginx-specific annotations don't apply.

The Service gets `vars.nginxIp` (from MetalLB, or k3s' or Cilium's load balancer without it) with `externalTrafficPolicy: Local`, which keeps the client's source address. Traefik trusts forwarded headers from nobody, so clients can't spoof their address with `X-Forwarded-For`. external-dns publishes routes' hostnames, pointing at `vars.nginxIp` (the Gateway reports it as its address).

Apps with `exposure = "vpn"` (Vaultwarden and Nextcloud from the catalog, by default) have no route: the VPN's Caddy serves them (see WireGuard below).

Cilium's own gateway (`ingress.implementation = "cilium"`, with `network.stack = "cilium"`) can take Traefik's place, and the two can be switched on a running cluster (VM-tested both ways). It doesn't take the edge proxy's PROXY protocol or per-app login (`auth = true`).

Whichever gateway runs, its app installs the Gateway API itself: upstream's `standard-install.yaml` for the release nixlab pins (`releases.gateway-api` in `pins/default.nix`), as is: the standard channel's CRDs and the release's ValidatingAdmissionPolicy `safe-upgrades.gateway.networking.k8s.io`, which refuses Gateway API CRDs older than that release, or experimental-channel CRDs over the standard ones. To install the experimental channel yourself, remove the policy and its binding first, and turn off the gateway app's self-heal, or the sync puts them back.

With the [edge proxy](#edge-proxy-haproxy) on, Traefik is a ClusterIP Service behind it instead, and takes each client's address from the PROXY protocol. A NetworkPolicy lets only HAProxy reach its listeners, so no other pod can claim someone else's address.

---

## The platform's web UIs

Each one has a route of its own, no `kubectl port-forward` needed:

| UI | Address | Default | Setting |
|---|---|---|---|
| Argo CD | `https://argocd.<domain>` | `lan` (its own login) | `gitops.ui` |
| Longhorn | `https://longhorn.<domain>` | behind the login, or VPN admins | `longhorn.ui` |
| Prometheus | `https://prometheus.<domain>` | behind the login, or VPN admins | `monitoring.prometheus.ui` |
| Alertmanager | `https://alertmanager.<domain>` | behind the login, or VPN admins | `monitoring.alertmanager.ui` |
| Grafana (full flavor) | `https://grafana.<domain>` | `lan` (its own login) | - |
| The internal CA | `https://ca.<domain>` | `lan` | `certManager.caPage` |

Longhorn, Prometheus and Alertmanager have no login of their own, and Longhorn's UI can delete volumes and backups, Alertmanager's silence alerts. So:

- **With single sign-on** (`sso.enable`, with Traefik), they're on `lan` behind nixlab's login: the first visit sends you to Dex, which signs in the `admin` group's VPN users (connect to the VPN for that; the session then works from your LAN too, for a week). Anyone else gets no further than the login, signed in or not. An identity (`ssoUser`) an admin shares with a device outside the admin group is left out, with a warning naming them: give admin devices an `ssoUser` of their own.
- **Without it**, they're only for the `admin` group, over the VPN (`exposure = "vpn"`, `vpnGroups = [ "admin" ]`); without the VPN, they have no route.
- **Never public without the login**: `exposure = "public"` for one of them is refused unless it's behind the login (`login = true`, which needs `sso.enable`).

Argo CD's UI has its own login (user `admin`; its first password is in the `argocd-initial-admin-secret` Secret: change it under User Info). Through the tunnel (`tunnel.enable`), where `lan` can't be told apart from the internet, and with Cilium's gateway without its lan address (`lanGatewayIp`), every UI defaults to `vpn` instead.

Each setting takes `enable`, `exposure` and `vpnGroups` (and `login`, for the three without a login):

```nix
# vars.nix
longhorn.ui.exposure = "lan";            # your LAN and the VPN, no login (your choice)
monitoring.alertmanager.ui.vpnGroups = [ "admin" "family" ];
gitops.ui.enable = false;                # no route for Argo CD
```

---

## Edge proxy (HAProxy)

*Optional: `edge.enable`, or `apps.telegram-proxy.enable`.*

**Namespace:** `gateway-system`  
**IP:** `vars.nginxIp`

HAProxy in TCP mode in front of the gateway, so one address and port 443 serve several things. Port 80 goes to the gateway. On 443 it reads the TLS server name: your domains (`domain`, `edge.domains`, and their subdomains) go to the gateway with the PROXY protocol, which carries the client's real address; VPN-only names (`auth.<domain>`, apps with `exposure = "vpn"`) are refused before TLS even starts; everything else goes to the Telegram proxy when it's on (its fake TLS names another site), otherwise to the gateway. Each `edge.tcp` port is forwarded as raw TCP, e.g. SSH to an app. The pod restarts when its configuration changes. See [Configuration: edge](./configuration.md#edge).

---

## [Pi-hole](https://pi-hole.net/)

**Namespace:** `pihole-system`  
**Chart:** `mojo2600/pihole`  
**Version:** configured in `modules/vars/derived.nix` (`versions.pihole`)  
**IP:** `vars.piholeIp` (shared by DNS and web UI)

Pi-hole provides LAN-wide DNS filtering and ad blocking. Both the DNS service (UDP/TCP 53) and the web UI share the same LoadBalancer IP (MetalLB's `metallb.universe.tf/allow-shared-ip`, or Cilium's `lbipam.cilium.io/sharing-key`). With `profile = "single"`, the web UI is only reached through the gateway (its port 80 would collide with the gateway's).

Upstream DNS: `vars.upstreamDns` (typically your router).

Custom DNS entries are injected at deploy time:
- `pihole.home` → `vars.piholeIp` (local admin UI access)
- each app with `exposure = "vpn"` → the VPN server address (`.1` of `vpn.subnet`, default `10.0.100.1`): the VPN proxy (Caddy).
- with [SSO](./sso.md), `auth.<vars.domain>` → the same VPN server address.

The gateway also serves the web UI at `http://pihole.home` and `http://pihole.test` (plain HTTP: LAN names have no public certificate).

The admin UI and API require the password from SOPS (`pihole_password`); Pi-hole never runs without one, because anyone who can reach it could rewrite DNS for your whole network. It is LAN-only: there is no public Ingress. Open `http://pihole.home/admin` from your LAN (with your device using `vars.piholeIp` for DNS).

---

## [ExternalDNS](https://github.com/kubernetes-sigs/external-dns) (Pi-hole)

**Namespace:** `dns-system`  
**Chart:** `external-dns/external-dns`

Watches HTTPRoutes, Ingress and Service objects and registers DNS entries in Pi-hole, so any app with a route gets a local DNS name without manual Pi-hole configuration.

It logs into the Pi-hole API with `pihole_password`. It runs with `--policy=upsert-only` and never deletes records. That's a limit of Pi-hole: it has no TXT records, so external-dns (0.24) can't keep a registry of which records are its own (`--registry=noop`), and with `--policy=sync` it would delete every Local DNS record it didn't make, yours included. So when you remove or rename an app, its old name stays in Pi-hole, pointing at the gateway: delete it in Pi-hole's web UI (Settings → Local DNS Records). Apps with `exposure = "vpn"` are excluded so they can't override their VPN-only entries.

---

## [ExternalDNS](https://github.com/kubernetes-sigs/external-dns) (Cloudflare)

**Namespace:** `dns-system`  
**Chart:** `external-dns/external-dns`

*Only with `cloudflare.enable = true`.*

A second ExternalDNS instance that registers public DNS records in Cloudflare. It watches the same objects but only registers hostnames that match `vars.domain`, from objects you annotate `nixlab/public: "true"` yourself; nixlab's own routes never are (their records would point at the gateway's LAN address). Public apps (`exposure = "public"`) get their record from DDNS instead, at your public IP; lan apps get none. `signal.<domain>` is left to DDNS, and VPN-only apps' hosts (`exposure = "vpn"`) are left out of both ExternalDNS instances (Pi-hole resolves them to the VPN server address). (Its records aren't proxied by Cloudflare: the chart has no such setting.)

Requires the Cloudflare API token (`cloudflare_token`, see [Managing Secrets](./secrets.md)), delivered as a Kubernetes Secret.

---

## [cert-manager](https://cert-manager.io/)

**Namespace:** `dns-system`  
**Chart:** `jetstack/cert-manager`

Issues TLS certificates. Which issuer depends on [`cloudflare.enable`](./configuration.md#cloudflareenable):

**With Cloudflare** (default): Let's Encrypt via DNS-01 challenge. DNS-01 is required for wildcard certificates and works without the cluster being publicly reachable (Cloudflare handles the challenge response).

Two ClusterIssuer resources are created:
- `letsencrypt-prod` - production certificates (used by all services)
- `letsencrypt-staging` - for testing without hitting rate limits

To use staging: change `tls.defaultIssuer` in `modules/vars/derived.nix` to `"letsencrypt-staging"`.

The Cloudflare API token is injected as a Kubernetes Secret from SOPS (`cloudflare_token`).

**Without Cloudflare**: an internal CA. A self-signed bootstrap issuer creates a 10-year CA certificate (`homelab-ca` Secret in `dns-system`), and the `homelab-ca` ClusterIssuer signs every certificate with it (e.g. those the VPN proxy serves). Devices must trust the CA once. Get its certificate either way:

- open `https://ca.<domain>` on the device (from your LAN or the VPN; `certManager.caPage`): it downloads the certificate and says how to trust it on macOS, Windows, iOS, Android, Linux and Firefox. Your browser warns about this one page, once.
- or on your computer: `nixlab ca --out nixlab-ca.crt` (or `nixlab ca` to print it), over SSH from a master.

Both serve only the public certificate, never a key; `nixlab ca` prints its SHA-256 fingerprint to compare with what a device shows. Then install it as a trusted root (NixOS: `security.pki.certificateFiles = [ ./nixlab-ca.crt ];`). Keep the CA's private key private: anyone with the `homelab-ca` Secret could mint certificates your devices trust.

---

## DDNS (Cloudflare)

*Only with `cloudflare.enable = true` and `cloudflare.ddns.enable` (on by default).* Without it, keep `wireguard_server_endpoint` reachable yourself (static IP, or your router's or another DDNS service).

**Namespace:** `dns-system`  
**Chart:** none (plain manifests)

A CronJob that runs every 5 minutes, resolves your public IP and updates Cloudflare A records (DNS-only, not proxied) for `vpn.<domain>`, `signal.<domain>` and `telegram.<domain>` (with their proxies on), so they keep pointing at your home IP even if it changes. With a static IP in `cloudflare.publicIp`, it writes that address instead of looking it up, and runs hourly. Your own records in `cloudflare.ddns.records` are kept up to date the same way, in any zone the token can edit; one with `ip = "..."` is pinned to that address. Every reply from Cloudflare is checked: a missing zone or a refused update fails the job, visibly in its logs. The script (`lib/ddns.nix`) is the same one the `nixlab-ddns` timer runs [without Kubernetes](./without-kubernetes.md#ddns).

The Cloudflare credentials are the same ones used by cert-manager.

---

## [WireGuard](https://www.wireguard.com/)

**Namespace:** `wireguard-system`  
**Image:** `lscr.io/linuxserver/wireguard`, pinned to a tag and digest  
**IP:** `vars.wireguardIp`

The WireGuard pod runs two containers (three with [SSO](./sso.md): Dex, the OIDC provider, next to Caddy):

**wireguard container**: the VPN server itself. The server config (`wg0.conf`) is generated from a template in a ConfigMap. An init container fills in the server private key and user public keys from the `wireguard-secrets` Secret (delivered from `secrets.yaml` by the `nixlab-secrets` app). A user whose public key isn't in that Secret yet (or isn't a WireGuard key) is left out, with a warning in the init container's log (`kubectl -n wireguard-system logs deploy/wireguard -c setup-config`), and everyone else connects; restart the pod once the key is there. Without the server's private key the pod doesn't start. The pod template carries a checksum of that ConfigMap, so adding a user or changing the Caddyfile restarts the pod automatically.

The server enforces per-peer access: non-admin peers may only use Pi-hole DNS (port 53), the Caddy proxy and their group's `allowedNetworks` (see [WireGuard VPN](./wireguard.md#access-groups)).

**[Caddy](https://caddyserver.com/) sidecar** (with [SSO](./sso.md) or an app with `exposure = "vpn"`): Caddy terminates HTTPS on port 443 of the WireGuard pod's IP (`10.0.100.1` inside the VPN). It serves each vpn app's host only to VPN users' addresses (or, with `vpnGroups`, those groups'), proxying to the app's Service, and with SSO it vouches for VPN users to Dex by their address. Everyone else gets a 403.

Its certificates are issued by cert-manager in `wireguard-system` (one per vpn app's host, and `sso-tls` for `auth.<vars.domain>`): Caddy can't mount Secrets from the apps' namespaces. Until one is issued (Let's Encrypt down, a rate limit), the pod starts anyway (WireGuard doesn't need them) and Caddy serves only the sites whose certificate is there; it restarts by itself when one appears or is renewed.

Pi-hole resolves those hosts to `10.0.100.1`, so VPN clients' HTTPS requests reach Caddy.

For managing VPN users, see [WireGuard VPN](./wireguard.md).

---

## Nextcloud

Nextcloud is an app from the [App Catalog](./catalog.md) (`apps.nextcloud.enable = true`), no longer part of the platform: see [Nextcloud](./nextcloud.md).

---

## [Signal proxy](https://github.com/signalapp/Signal-TLS-Proxy)

*From the [App Catalog](./catalog.md): `apps.signal-proxy.enable` (needs Cloudflare; Kubernetes only).*

**Namespace:** `signal-proxy`  
**URL:** `https://signal.<vars.domain>`

*Only with `cloudflare.enable = true`:* Signal clients verify the proxy's certificate against public CAs and find it via public DNS.

A Signal messenger proxy that lets Signal clients connect through your cluster instead of directly to Signal's servers. Useful for regions where Signal is blocked.

The gateway passes the TLS stream through untouched (a passthrough listener and a `TLSRoute`) to the proxy pod, which presents a cert-manager certificate for `signal.<domain>`. The Deployment has no fixed `replicas`: its HorizontalPodAutoscaler owns that.

---

## Telegram proxy ([mtg](https://github.com/9seconds/mtg))

*From the [App Catalog](./catalog.md): `apps.telegram-proxy.enable` (Kubernetes only).*

**Namespace:** `telegram-proxy`  
**Address:** `telegram.<vars.domain>:443`

An MTProto proxy for Telegram with fake TLS: its traffic looks like HTTPS to `www.google.com`, which makes it hard to block. It runs behind the [edge proxy](#edge-proxy-haproxy), which hands it every TLS connection on port 443 that isn't for one of your domains, so it shares the port with your websites. Its secret comes from `telegram_proxy_secret`; clients use `ee` + that secret + `7777772e676f6f676c652e636f6d` (hex for `www.google.com`). See [Configuration: the proxies](./configuration.md#the-proxies-appssignal-proxy-appstelegram-proxy).
