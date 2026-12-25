# Adding Apps

This page is for adding your own app to your lab, beyond the [App Catalog](./catalog.md). You'll end with a file in `apps/` that nixlab turns into a running app: an address, a certificate, backups and a monitor.

There are three ways to add an [app](./glossary.md#app), from least to most work:

| | How | For |
|---|---|---|
| **From the catalog** | `apps.jellyfin.enable = true;` in `vars.nix` | popular apps nixlab already knows. They're set up and tested, nothing else to write. See the [App Catalog](./catalog.md). |
| **Any container [image](./glossary.md#image)** | `nixlab new-app <name> <image> <port>` | anything with a Docker image. One short file in `apps/`. |
| **A Compose file or a Helm [chart](./glossary.md#chart)** | `nixlab.composeApp`, `nixlab.chartApp` | apps that ship as several containers, or as a chart. |

Whichever you pick, the app gets:

- an address, `https://<app>.<domain>`, with a certificate
- a DNS name
- its data kept and backed up
- a monitor on the status page

Your own apps live in `apps/`, one file each: `apps/<name>.nix`, or `apps/<name>/default.nix` for bigger ones. nixlab picks up every file there automatically.

A file starting with `_` is skipped. `apps/_example.nix` is an example. Renaming an app to `_name.nix` turns it off: Argo CD removes it from the cluster, along with what it deployed. Its volumes stay.

This page covers the everyday options. Every option of every helper, and writing Kubernetes objects yourself, is in [Apps in Depth](./app-modules.md).

## The quick way

```bash
nixlab new-app uptime-kuma docker.io/louislam/uptime-kuma:1.23.16 3001
```

creates `apps/uptime-kuma.nix`, with the image pinned to its current digest:

```nix
# apps/uptime-kuma.nix
# uptime-kuma: https://uptime-kuma.<your domain> (your LAN and the VPN: exposure = "lan").
# All options: nixlab's docs/adding-charts.md (nixlab.webApp).
{ nixlab, ... }:

nixlab.webApp {
  name = "uptime-kuma";
  image = "docker.io/louislam/uptime-kuma:1.23.16@sha256:...";
  port = 3001;

  # Persistent storage (Longhorn, backed up with everything else):
  # storage."/data" = "1Gi";

  # ... (commented-out env, secretEnv and host: uncomment what you need)
}
```

Preview it with `nixlab render` (output in `./result/uptime-kuma`).

`new-app` commits the file and pushes it. In a terminal, it asks first: you can say no, then adjust the file and commit it yourself. `--no-commit` skips the commit the same way. A few minutes after the push, the app is live at `https://uptime-kuma.<your domain>`.

### What you get

The app runs as a container in Kubernetes. You get:

- a route through the gateway, `https://<name>.<domain>`, with a certificate
- a DNS name in Pi-hole
- a volume for every `storage` entry, backed up, never deleted by accident

The options you'll use most:

| Option | Default | |
|---|---|---|
| `name` | (required) | the app's name and address: lowercase, digits, dashes |
| `image` | (required) | pin a version, never `:latest` (`new-app` pins it for you) |
| `port` | (required) | the port the container listens on |
| `host` | `"<name>.<domain>"` | another address, e.g. `"status.${nixlab.vars.domain}"`. `null` means no address at all. |
| `storage` | `{ }` | data to keep: `{ "/data" = "1Gi"; }` |
| `env` | `{ }` | environment variables: `{ TZ = "Europe/Berlin"; }` |
| `secretEnv`, `secrets` | `{ }` | passwords and keys, see [Secrets](#secrets) |

There are more options: resources, sidecars, custom routes, extra Kubernetes objects. See [`nixlab.webApp` in Apps in Depth](./app-modules.md#nixlabwebapp).

### Who can reach an app: exposure

Every app has an [exposure](./glossary.md#exposure) level, one setting that decides who reaches it. **Apps are private unless you say otherwise.**

| `exposure` | Who reaches it | Route | Public DNS (with Cloudflare) |
|---|---|---|---|
| `"lan"` (default) | your LAN and the VPN | yes, with an allow-list by client address | none: Pi-hole resolves it on the LAN |
| `"public"` | anyone who reaches your gateway | yes | a record at your public IP (DDNS) |
| `"vpn"` | only your VPN users (`vpnGroups`: only those groups'), through the VPN | none: the VPN's own proxy serves it | none: Pi-hole resolves it to the VPN server address |
| `"none"` | nobody: the app runs, cluster-internal | none | none |

```nix
# apps/myapp.nix
nixlab.webApp {
  name = "myapp";
  # ...
  exposure = "public"; # on the internet (think about its login: auth = true below)
}
```

`exposure` works the same way on `nixlab.webApp`, `nixlab.app` (both [runtimes](./glossary.md#runtime)), `nixlab.composeApp` and `nixlab.chartApp`. Catalog apps set it as `apps.<name>.exposure` in `vars.nix`; each one has its own default, shown in the [catalog](./catalog.md) (Vaultwarden's is `"vpn"`). `host = null` still means no route at all, whatever `exposure` is.

**Defaults.** The default is `"lan"`. A host under one of `edge.domains` (other domains your gateway serves, such as a public website) defaults to `"public"` instead. An explicit `exposure` always wins over both defaults.

nixlab's own pages default this way:

- Pi-hole and Grafana: `"lan"`
- the status page: follows `statusPage.exposure` (`"lan"` or `"vpn"`)
- the login page, `login.<domain>`: `"public"` as soon as one app behind the login is public, otherwise `"lan"`. Whoever reaches a protected app must also reach its login, and the login page only lets in `auth.allowedEmails`.
- the Signal and Telegram proxies: no `exposure` at all. They're public by nature, for people elsewhere, and the edge proxy routes them rather than treating them as apps.

**How "lan" is enforced.** nixlab checks the client's address against three ranges: `lan.subnet`, the pod network (`10.42.0.0/16`), and `vpn.subnet`. VPN users reach the gateway through the WireGuard pod, which is in the pod network; in-cluster callers come from it too. Anyone outside these ranges gets `403 Forbidden`.

How each gateway enforces it:

- **Traefik** (the default gateway) uses an allow-list middleware on the app's route. Traefik sees each client's real address two ways: through the edge proxy, by the PROXY protocol (trusted only from the pod network, and only HAProxy may use it to reach Traefik); otherwise, because the gateway's LoadBalancer Service keeps the real address (`externalTrafficPolicy: Local`). MetalLB and Cilium then answer only from the [node](./glossary.md#node) running Traefik. k3s' own load balancer (`profile = "single"`, or MetalLB off) hides the real address, so on one machine Traefik takes the node's ports 80 and 443 itself instead. On several nodes without MetalLB, lan apps are refused.
- **Cilium's gateway** (`gateway.implementation = "cilium"`) has no per-route source filter in the Gateway API. So lan apps get a second gateway at its own address, `lanGatewayIp`, from your pool (not the address your router forwards). Its Service accepts only the three ranges above, enforced by Cilium's own load balancer before traffic reaches Envoy, and Pi-hole resolves lan apps' names to it. On one machine (`profile = "single"`), Cilium isn't supported at all, because there's no address pool; Traefik handles it there instead.
- **Without Kubernetes,** Caddy answers lan apps only from `lan.subnet`, `vpn.subnet` and the machine itself.

**How "vpn" works.** The app gets no gateway route, listener or certificate. Instead, Caddy in the WireGuard pod (the same pod [single sign-on](./glossary.md#sso) runs behind) serves the app's host on the VPN server address, `10.0.100.1`, with its own certificate from cert-manager, and proxies to the app's Service. The Service itself stays, so other apps still reach it directly.

Pi-hole resolves the host to `10.0.100.1`. ExternalDNS leaves it out, and the edge proxy refuses its name, so it's unreachable outside the VPN.

Caddy lets in only VPN addresses (`vpn.subnet`), regardless of the peer's group, because reaching Caddy isn't forwarding: the group's `allowedNetworks` don't apply here. Anyone else gets `403`.

To limit a vpn app to some groups, by their users' VPN addresses:

```nix
nixlab.webApp {
  name = "photos";
  # ...
  exposure = "vpn";
  vpnGroups = [ "family" "admin" ]; # every other VPN user gets 403
}
```

`vpnGroups` works the same way as `apps.<name>.vpnGroups`. It's an error to name an unknown group, an empty list, or `vpnGroups` without `exposure = "vpn"`.

`"vpn"` needs the VPN on (`vpn.enable`; naming an app otherwise is an error) and, on Kubernetes, cert-manager. It doesn't combine with `auth = true`, because the login belongs to the gateway, which `"vpn"` bypasses. It works the same with Cilium's gateway (the gateway isn't involved there either) and without Kubernetes, where the master's own Caddy serves the app only to the VPN ([Without Kubernetes](./without-kubernetes.md#the-vpn)).

The status page checks a vpn app at its Service, like every app. Devices need the VPN server address in their `AllowedIPs`, and the tunnel's DNS ([WireGuard VPN](./wireguard.md#vpn-only-apps)).

**What it doesn't do.** The allow-list works by address, so every device on your LAN reaches lan apps, guests included. It isn't a login (`auth = true` and SSO are that), and it isn't network isolation.

nixlab refuses it where the client's address can't be trusted. With the tunnel on (`tunnel.enable`), everything arriving through it carries the master's own address, so set your apps to `"public"` or `"none"` instead; Pi-hole's and Grafana's pages stay reachable through the tunnel too, behind their passwords.

IPv6 doesn't reach lan apps either way: the gateway's addresses are IPv4 (k3s and MetalLB are set up single-stack), and [natively](./glossary.md#native), Caddy refuses lan apps to any IPv6 client except the machine itself (`::1`). A node's global IPv6 address doesn't open them.

Exposing an app publicly also needs port 443 forwarded to `gateway.address`, and some thought about its login.

**Public DNS.** With Cloudflare, public apps get a DNS record at your public IP, kept up to date by the DDNS job; lan apps get none. `vpn.<domain>` and any name you list in `cloudflare.ddns.records` win over the DDNS job's own records. Before this feature, nixlab published no DNS record for any app.

Cloudflare's ExternalDNS publishes only objects you annotate yourself with `nixlab/public: "true"`. nixlab's own routes never carry that annotation, because their records would point at the gateway's LAN address.

VPN peers in the `admin` group already reach lan apps. For other groups, add `vars.gateway.address` (and, with Cilium's gateway, `lanGatewayIp`) to the group's `allowedNetworks` and to the peer's `AllowedIPs` (see [WireGuard VPN](./wireguard.md#access-groups)).

### Apps are isolated from each other

**In short.** Each app's namespace lets in only its own pods, the gateway (if the app has a route), the VPN (for vpn apps), the status page and monitoring. Nothing else gets in.

nixlab lets in whatever the [render](./glossary.md#render) shows must get in, **automatically**: the Kubernetes API server for a chart's webhook, and anyone for a LoadBalancer or NodePort Service with `externalTrafficPolicy` Cluster.

For one app to call another, say so once, on either side:

- on the caller: `calls = [ "postgres" ];` (`apps.<name>.calls` in `vars.nix`)
- on the callee: `allowFrom = [ "homepage" ];`

Both take app names. `isolation = false` turns isolation off for one app. `nixlab status --offline` shows each namespace's isolation and who gets in; `nixlab status` shows how many connections it refused in the last hour.

`exposure` decides who reaches an app from outside the cluster. Inside the cluster, each app's namespace lets in only what needs it, so a compromised app can't move on to your other apps or their databases.

Every namespace an app helper renders into gets a NetworkPolicy, `nixlab-isolation-<app>`, that selects all its pods. This covers `webApp`, `app` and `composeApp` on Kubernetes, `chartApp`, `database`, catalog apps on Kubernetes, and nixlab's own status page and login.

The policy lets in only:

| From | When |
|---|---|
| pods in the same namespace | always: the app, its database, sidecars, a chart's other components, its backup jobs |
| the gateway's namespace (`gateway-system`: Traefik) | the gateway routes the app (`"lan"` or `"public"`) |
| the edge proxy (HAProxy, in `gateway-system`), to a Service's pods on its port | an `edge.tcp` port forwards to that Service (`<service>.<namespace>.svc.cluster.local:<port>`; its whole namespace if the render doesn't have the Service) |
| Cilium's gateway (`gateway.implementation = "cilium"`) | the same; its proxy (Envoy) isn't a pod, so a CiliumNetworkPolicy, `nixlab-isolation-<app>-gateway`, lets in Cilium's `ingress` identity |
| the VPN's namespace (`wireguard-system`: its Caddy) | `exposure = "vpn"` |
| the status page (`status`) | it's on (`statusPage.enable`) and the app has a route |
| monitoring (`monitoring`) | it's on (`monitoring.enable`): Prometheus scrapes what a chart or you monitor (not databases) |
| the apps (their namespace) or namespaces in `allowFrom` | you name them |
| the apps whose `calls` name it | they name it |
| the nodes, to a webhook's pods on its port | automatic: a ValidatingWebhookConfiguration, MutatingWebhookConfiguration, APIService or CRD conversion webhook in the render points at a Service in the namespace |
| anyone, to a LoadBalancer's pods on its ports | automatic: a LoadBalancer or NodePort Service there with `externalTrafficPolicy` Cluster (the default) |

**One app calling another.** Write it on the caller, where the dependency is (its settings already name the other app's address):

```nix
nixlab.webApp {
  name = "paperless";
  # ...
  calls = [ "paperless-db" "redis" ]; # each lets paperless' namespace in
}
```

Or write it on the called app, for callers you don't write yourself: `allowFrom = [ "homepage" ];` lets the homepage widget query its API.

Both take app names. An app's namespace is its own name, unless it sets `namespace`. `allowFrom` also takes namespace names directly. A name that's neither an app nor a namespace of your [lab](./glossary.md#lab) stops the render, and the error lists the apps there are.

For a catalog app, set these in `vars.nix`: `apps.<name>.calls` and `apps.<name>.allowFrom`.

**What's let in automatically.** Two cases get their own policy, next to the Service they apply to (`nixlab-isolation-webhook-<service>`, `nixlab-isolation-lb-<service>`, annotated `nixlab.dev/allows` with why). Each selects only that Service's pods, on its target ports, so charts work as they come, in their own isolated namespace:

- **Webhooks.** The API server runs on the masters, outside any pod, and calls a chart's admission or conversion webhook from there. With flannel, a pod on another node sees the master's flannel address, which is in the pod network; k3s' kube-router can't tell nodes' flannel addresses from pods' addresses, so the policy lets in the LAN and the pod network on that port, meaning pods may reach that port too. With Cilium, a CiliumNetworkPolicy lets in the `kube-apiserver`, `remote-node` and `host` identities instead, because Cilium's ipBlocks can't select nodes.
- **LoadBalancer and NodePort Services with `externalTrafficPolicy` Cluster.** Such a Service is reachable by anyone who reaches its address. Traffic arriving through another node carries that node's address, not the client's, so no policy can tell the two apart: its ports are open to anyone, pods included (with Cilium, the `all` entity). That's what the Service already means; keep it off the LAN if that's too much. `externalTrafficPolicy: Local` keeps the real client address but gets nothing automatically: add a policy of your own in `extraResources` to let its clients in.

- **The namespace is the unit.** Policies add up: apps sharing a namespace (an app and its `database`) reach each other, and what one of them lets in reaches all of them.
- **Not affected.** The kubelet's health checks come from the node itself. Both network stacks let these through regardless of policy (k3s' kube-router with flannel, via its "from local node" rule; Cilium, via `allow-localhost`, on by default). Native apps have no pods to isolate, since only the gateway reaches their ports. Single sign-on goes from the app to Dex, in the VPN's namespace, which isn't isolated.
- **Not restricted yet: outgoing traffic.** Apps still reach anything outbound: DNS, the internet, your S3, other apps' namespaces that let them in. Default-deny egress is a coming step.
- **Something else must reach the app**, such as a node's host-network process on another node, or a LoadBalancer with `Local`. Add a NetworkPolicy of your own in `extraResources`. Or set `isolation = false` (`apps.<name>.isolation = false`) to open the app's namespace to every pod and node. `networkPolicies.enable = false` in `vars.nix` turns the policies off for the whole lab.
- **Enforced by** k3s' network policy controller (kube-router) with flannel, or by Cilium itself with Cilium (`network.stack`). Both are on by default: nothing to set up.

**Seeing what's allowed, and what's refused.** `nixlab status --offline` ends with a table of every app namespace: its apps, isolation on or off, and who gets in (the gateway, the VPN, the status page, monitoring, apps by name, the automatic allows).

A connection the policies refuse times out: the packet is dropped, not answered.

With flannel, every refused connection is in the journal of the node running the pod that refused it: `journalctl -t ulogd`. One line per packet: `SRC=` is the caller's address, `DST=` and `DPT=` are the pod and port, at most 10 lines a minute per pod. Lines starting `DROP by policy` are kube-router's notes per policy; they're written for packets another policy then lets in too, not only for refusals. `nixlab status` counts the last hour's drops per node.

With Cilium, its agent on that node shows them instead: `kubectl -n kube-system exec <the cilium pod on that node> -- hubble observe --verdict DROPPED` (or `cilium-dbg monitor --type drop`). With monitoring on, `nixlab status` shows each node's count since its agent started, and `NetworkPolicyDrops` alerts when a node keeps refusing ([Alerts Reference](./alerts.md#isolation)).

## Requiring a login

`auth = true;` puts an app behind a login. Only the people you list get in, after logging in with GitHub, Google or another OIDC [provider](./glossary.md#provider). Use it for an app you expose on the internet that has no login of its own, or a weak one.

```nix
# vars.nix
auth = {
  provider = "github"; # or "google", or "oidc" with oidcIssuer
  allowedEmails = [
    "you@example.com"
    "partner@example.com"
  ];
};
```

```nix
# apps/myapp.nix
{ nixlab, ... }:

nixlab.webApp {
  name = "myapp";
  # ...
  auth = true;
}
```

1. Create an OAuth app at your provider. For GitHub, that's Settings → Developer settings → OAuth Apps. Its callback URL is `https://login.<domain>/oauth2/callback`.
2. Run `nixlab secrets sync`, and give it the client ID and secret when asked.

Logging in once covers every app behind the login. The session cookie is set for the whole domain (`.<domain>`), so your browser sends it to every app at `<something>.<domain>`, including apps without `auth = true`. This has to be this way: the login at `login.<domain>` sets the cookie, and each app's host must send that same cookie back for the gateway to let you in.

The cookie is encrypted and HTTP-only. Still, an app on your domain that you don't trust could read the requests it gets, cookie included, so put apps you don't trust on another domain.

Only `allowedEmails` get in. The provider turns away any other account it knows. The app receives the person's email in the `X-Auth-Request-Email` header.

This works with Traefik, the default gateway, and natively (`runtime = "native"`, with or without Kubernetes). Next to Kubernetes, a native app's route goes through Traefik's login like any app's route. Without Kubernetes, Caddy on the gateway's node asks the same login before the app: oauth2-proxy there, with the same provider, Secret and `allowedEmails`.

If the login is down, protected apps are unreachable. They never fall open.

## A status page for your apps

`statusPage.enable = true;` in `vars.nix` runs [Gatus](https://github.com/TwiN/gatus) at `https://status.<domain>`, with a monitor per app. You don't list them yourself: every app with a route (`webApp`, `app`, `chartApp`, `composeApp`, native apps) gets a monitor automatically, checked every minute from inside the cluster, through its Service. The page groups apps by namespace, so apps sharing a namespace are shown together, and lists them by host, the same with or without Kubernetes.

An app is up when its address answers below 400 at `/`. If that's a redirect to a login page or too slow, give the app a better path:

```nix
# apps/myapp.nix
{ nixlab, ... }:

nixlab.webApp {
  name = "myapp";
  # ...
  healthcheck = "/health";
}
```

To list every app's address, where it runs and whether it's backed up from your repository, without the cluster: `nixlab status --offline`.

## Devices (Zigbee sticks, serial adapters)

`devices` gives an app's container a device plugged into a node:

```nix
# apps/zigbee2mqtt.nix
{ nixlab, ... }:

nixlab.webApp {
  name = "zigbee2mqtt";
  image = "docker.io/koenkk/zigbee2mqtt:2.6.0";
  port = 8080;
  devices = [ "/dev/serial/by-id/usb-ITead_Sonoff_Zigbee-if00" ];
  node = "mymaster"; # the node the stick is plugged into
}
```

- **On Kubernetes,** the pod runs on `node`, with the device mounted from it. Using a host device needs a **privileged** container, which has full access to that node: only use images you trust.
- **Natively** (`nixlab.app` with `runtime = "native"`), Podman passes just the device, without privileges.
- Prefer the `/dev/serial/by-id/...` name over `/dev/ttyUSB0`: it stays the same across reboots and replugging.

## Outgoing traffic through a VPN

`vpnEgress` sends an app's outgoing traffic through a commercial VPN provider ([gluetun](https://github.com/qdm12/gluetun) supports most of them), for example a download client:

```nix
# apps/qbittorrent.nix
{ nixlab, ... }:

nixlab.webApp {
  name = "qbittorrent";
  image = "...";
  port = 8080;
  vpnEgress = {
    provider = "mullvad";
    env = {
      VPN_TYPE = "wireguard";
      SERVER_COUNTRIES = "Netherlands";
    };
    secretEnv.WIREGUARD_PRIVATE_KEY = {
      secret = "qbittorrent-vpn";
      key = "private-key";
    };
  };
  secrets.qbittorrent-vpn.private-key = "qbittorrent_vpn_key"; # nixlab secrets set
}
```

- **A kill switch:** gluetun starts before the app and blocks everything that doesn't go through the tunnel. If the VPN drops, the app is cut off rather than using your home connection.
- **The app stays reachable** through the gateway at its address, and still reaches cluster DNS and Services.
- **Settings** are gluetun's environment variables (`env`, and `secretEnv` for credentials): see gluetun's wiki for your provider.

nixlab tests the pod it generates, but not a live VPN connection: that needs a provider account. Check the first time with `kubectl -n <app> logs deploy/<app> -c vpn`.

## From a Compose file

Most self-hosted apps ship a `docker-compose.yml`. Put it next to your app file and point `nixlab.composeApp` at it:

```nix
# apps/paperless.nix
{ nixlab, ... }:

nixlab.composeApp {
  name = "paperless";
  file = ./paperless/docker-compose.yml;
  service = "webserver"; # the one the route goes to (default: the only service with ports)
  volumeSizes.data = "10Gi"; # per named volume (default 1Gi)
}
```

It becomes one app, like `nixlab.webApp`:

- **The route:** `service` gets `https://paperless.<domain>`, on the container side of its first `ports` entry (or `port = ...;`).
- **The other services** (database, Redis…) run next to it in the same pod, and reach each other by their Compose names, as in Compose. So two services can't listen on the same port.
- **Named volumes** become volumes, backed up like any app's.
- **`environment`, `command` and `entrypoint`** carry over, and so do `user` (as numbers), `working_dir`, `cap_add`/`cap_drop`, `extra_hosts`, `tmpfs` (in memory) and the routed service's `devices`.
- **Ignored:** `depends_on`, healthchecks and `restart` (Kubernetes restarts a service until what it needs is up), `container_name`, `labels`, `logging`, `expose`, `links` and `networks` (the services share one network).

Not supported. Each gives an error saying what to do instead:

- **bind mounts** (`./data:/data`): use a named volume, so the data is backed up.
- **`build`:** push the image to a registry first.
- **`env_file`:** put values in `environment`, and passwords in `secretEnv` (any `webApp` setting works here too).
- **any other key** (`privileged`, `network_mode`, `secrets`, `configs`, `security_opt`, ...): nixlab refuses it rather than run the service without it.

**Natively on a node:** add `runtime = "native"; node = "<hostname>";` and the same file runs under Podman on that node, without Kubernetes.

- **The route:** `service` gets the route, on the node's side of its first `ports` entry (`"8080:80"`: 8080).
- **The other services** run in the same network as it and reach each other by their Compose names, as on Kubernetes. They restart with it.
- **Named volumes** become directories on the node (`/var/lib/nixlab/<name>/<volume>`), kept across reboots and backed up like other native data.

See the next section for what native apps trade away (no moving to another node if this one fails).

## On Kubernetes or natively on a node

`nixlab.app` describes an app once and lets you choose where it runs:

```nix
# apps/jellyfin.nix
{ nixlab, ... }:

nixlab.app {
  name = "jellyfin";
  port = 8096;
  image = "docker.io/jellyfin/jellyfin:10.11.0";
  state."/config" = "10Gi";

  runtime = "native"; # or "kubernetes" (the default)
  node = "mymaster"; # native: the node it runs on
}
```

- **`runtime = "kubernetes"`:** the same as `nixlab.webApp` (`state` becomes its volumes).
- **`runtime = "native"`:** the container runs under Podman as a systemd service on `node`. With `nixos = { services.uptime-kuma.enable = true; };` instead of `image`, the app runs from its NixOS module.

Either way it gets:

- **a route:** `https://<name>.<domain>` with a certificate and a DNS name. The gateway reaches a native app at the node's address, so the node needs `address` in `vars.nix`. The port stays closed to your LAN: it accepts the nodes' fixed addresses only (the gateway on another node comes from that node's address), so give every node its `address`, or a gateway pod on a node without one can't reach the app.
- **its data kept:** across reboots on a native app (the root is wiped at boot).
- **backups:** with `backups.apps.enable`, native apps back up to the same S3 target and the same repositories as on Kubernetes, one per `state` path (named after its volume: `<namespace>-<name>-<path as name>`). So switching `runtime` takes the data along ([how](./catalog-entries-switching.md#switching-an-app-between-kubernetes-and-native)). A native app stops while it's backed up, so its files are copied at rest. One with `stateOn = "nas"` isn't backed up this way; the NAS's own snapshots keep it instead.
- **its Secrets:** `secretEnv.API_KEY = { secret = "myapp-credentials"; key = "api-key"; }` reads the same `secrets/k8s/` files either way.
- **an alert:** with monitoring on, `NixlabNativeAppDown` fires if a native app stops running.

**Data on the NAS.** With the [NAS](./nas.md) on, `stateOn = "nas";` keeps a native app's `state` there instead of on its node. The NAS keeps a dataset per app (`tank/apps/<app>`, with its own snapshots), and the node mounts it over NFS. Moving the app to another node is then just changing `node`, with no copy needed. The trade-off: the app needs the NAS up, and the NAS's disks and snapshots protect the data instead of restic.

Catalog apps choose the same way, with `apps.<name>.runtime` (by default Kubernetes when the lab runs it).

**Choosing:**

- **Native:** less memory, NixOS's own modules, and devices such as a Zigbee stick or a GPU without extra setup.
- **Kubernetes:** moves to another node if its node fails. A native app is down while its node is.

**Switching an app.** Set its `runtime` (and `node`) and push. With per-app backups to S3 on, its data goes along: the side it leaves hands the data over, and the side it reaches takes it before the app starts ([Switching an app between Kubernetes and native](./catalog-entries-switching.md#switching-an-app-between-kubernetes-and-native)). Without per-app backups, restore the data from a backup yourself.

With [GitOps](./glossary.md#gitops), a Kubernetes app's old volume stays until you delete it: nixlab never prunes volumes.

## Secrets

Declare the Secrets an app needs next to it. They're encrypted in your repo, and decrypted in the cluster:

```nix
# apps/myapp.nix
{ nixlab, ... }:

nixlab.webApp {
  name = "myapp";
  # ...
  secrets.myapp-credentials = {
    password.generate = 32; # random
    api-key = "myapp_api_key"; # from elsewhere: you're asked for it
  };
  secretEnv.DB_PASSWORD = {
    secret = "myapp-credentials";
    key = "password";
  };
}
```

Then run `nixlab secrets sync`: it creates `secrets/k8s/myapp/myapp-credentials.yaml`. Commit and push.

Charts use the Secret the same way, through `valueFrom.secretKeyRef` or a chart's `existingSecret` option. In a plain nixidy module, declare it with `nixlab.appSecrets.myapp-credentials = { namespace = "myapp"; keys = { ... }; };`. See [Managing Secrets](./secrets.md#your-apps-secrets).

## Preview and deploy

`nix fmt` formats your app files (and the rest of your repo's Nix) with nixfmt. Render locally and look at the output (one directory per app):

```bash
nixlab render
ls result/myapp
```

New files must be known to git (`git add`) before Nix sees them; `new-app` does that for you.

Then commit and push to `main`. The **Render k8s manifests** workflow commits the YAML to `renderedBranch`, and Argo CD applies it within a few minutes:

```bash
kubectl -n argocd get applications
```

## A Helm chart

For an app that comes as a Helm chart, pin the chart in `pins/default.nix` and use `nixlab.chartApp`: it gets the same route, certificate and backups as any app. See [`nixlab.chartApp`](./app-modules.md#nixlabchartapp).

## A database

`nixlab.database` gives an app its own PostgreSQL, with a generated password and backups. See [`nixlab.database`](./app-modules.md#nixlabdatabase).

## Changing nixlab's own apps

To change Traefik, Pi-hole, monitoring or any other app nixlab runs for you, use `overrides` in `vars.nix`: see [Customizing nixlab](./customizing.md).
