# Adding Apps

There are three ways to add an [app](./glossary.md#app), from least to most work:

| | How | For |
|---|---|---|
| **From the catalog** | `apps.jellyfin.enable = true;` in `vars.nix` | popular apps nixlab already knows: set up, tested, nothing else to write. See the [App Catalog](./catalog.md). |
| **Any container [image](./glossary.md#image)** | `nixlab new-app <name> <image> <port>` | anything with a Docker image: one short file in `apps/` |
| **A Compose file or a Helm [chart](./glossary.md#chart)** | `nixlab.composeApp`, `nixlab.chartApp` | apps that ship as several containers or as a chart |

Whichever you pick, the app gets an address (`https://<app>.<domain>`) with a certificate, a DNS name, its data kept and backed up, and a monitor on the status page.

Your own apps live in `apps/`, one file each: `apps/<name>.nix` (or `apps/<name>/default.nix` for bigger ones). Every file there is picked up automatically. Files starting with `_` are skipped: `apps/_example.nix` is an example, and renaming an app to `_name.nix` turns it off. Under Argo CD, an app turned off or removed from `apps/` is removed from the cluster with what it deployed; its volumes stay.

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

Preview it with `nixlab render` (output in `./result/uptime-kuma`). `new-app` commits the file and pushes it: in a terminal it asks first, so you can say no, adjust the file and commit it yourself (`--no-commit` does the same). A few minutes after the push it's at `https://uptime-kuma.<your domain>`.

### What you get

The app runs as a container in Kubernetes, with a route through the gateway at `https://<name>.<domain>` (a certificate included), a DNS name in Pi-hole, and a volume for every `storage` entry, backed up and never deleted by accident.

The options you'll use most:

| Option | Default | |
|---|---|---|
| `name` | (required) | the app's name and address: lowercase, digits, dashes |
| `image` | (required) | pin a version, never `:latest` (`new-app` pins it for you) |
| `port` | (required) | the port the container listens on |
| `host` | `"<name>.<domain>"` | another address, e.g. `"status.${nixlab.vars.domain}"`; `null` for none |
| `storage` | `{ }` | data to keep: `{ "/data" = "1Gi"; }` |
| `env` | `{ }` | environment variables: `{ TZ = "Europe/Berlin"; }` |
| `secretEnv`, `secrets` | `{ }` | passwords and keys, see [Secrets](#secrets) |

There are more (resources, sidecars, custom routes, extra Kubernetes objects): see [`nixlab.webApp` in Apps in Depth](./app-modules.md#nixlabwebapp).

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

`exposure` works the same on `nixlab.webApp`, `nixlab.app` (both [runtimes](./glossary.md#runtime)), `nixlab.composeApp` and `nixlab.chartApp`, and for catalog apps as `apps.<name>.exposure` in `vars.nix` (each catalog app has its own default, shown in the [catalog](./catalog.md): Vaultwarden's is `"vpn"`). `host = null` still means no route at all.

**Defaults.** `"lan"`, except for a host under one of `edge.domains` (other domains your gateway serves, such as a public website), which is `"public"`; an explicit `exposure` always wins. nixlab's own pages: Pi-hole's and Grafana's are lan; the status page follows `statusPage.exposure` (`"lan"`, or `"vpn"`); the login page (`login.<domain>`) is public as soon as one app behind the login is public (whoever reaches the app must reach its login, and the page only lets in `auth.allowedEmails`), otherwise lan. The Signal and Telegram proxies are public by nature: they're for people elsewhere, routed by the edge proxy rather than as apps, so they take no `exposure`.

**How "lan" is enforced.** By the client's address: `lan.subnet`, the pod network (`10.42.0.0/16`: VPN users reach the gateway through the WireGuard pod, and in-cluster callers come from it) and `vpn.subnet`. Anyone else gets `403 Forbidden`.

- **Traefik** (the default gateway): an allow-list middleware on the app's route. Traefik sees each client's own address: through the edge proxy by the PROXY protocol (trusted only from the pod network, which only HAProxy may use to reach Traefik), and otherwise because the gateway's LoadBalancer Service keeps it (`externalTrafficPolicy: Local`; MetalLB and Cilium then answer only from the [node](./glossary.md#node) running Traefik). k3s' own load balancer (`profile = "single"`, or MetalLB off) hides it, so on one machine Traefik takes the node's ports 80 and 443 itself instead; on several nodes without MetalLB, lan apps are refused.
- **Cilium's gateway** (`ingress.implementation = "cilium"`): the Gateway API has no per-route source filter, so lan apps get a second gateway at its own address, `lanGatewayIp` (from your pool, and not the one your router forwards). Its Service takes only the ranges above (`loadBalancerSourceRanges`, enforced by Cilium's load balancer before the traffic reaches Envoy), and Pi-hole resolves lan apps' names to it. On one machine (`profile = "single"`) Cilium isn't supported at all (no address pool), so there it's Traefik.
- **Without Kubernetes:** Caddy answers lan apps only from `lan.subnet`, `vpn.subnet` and the machine itself.

**How "vpn" works.** The app gets no gateway route, listener or certificate there. Caddy in the WireGuard pod (the one [single sign-on](./glossary.md#sso) is behind) serves its host on the VPN server address (`10.0.100.1`), with a certificate of its own from cert-manager, and proxies to the app's Service; the Service stays, so other apps still reach it. Pi-hole resolves the host to `10.0.100.1`, ExternalDNS leaves it out, and the edge proxy refuses its name. Caddy lets in only VPN addresses (`vpn.subnet`), whatever the peer's group: reaching Caddy isn't forwarding, so the group's `allowedNetworks` don't matter, and anyone else gets `403`. To limit it to some groups, by their users' VPN addresses:

```nix
nixlab.webApp {
  name = "photos";
  # ...
  exposure = "vpn";
  vpnGroups = [ "family" "admin" ]; # every other VPN user gets 403
}
```

`vpnGroups` works on the same helpers and as `apps.<name>.vpnGroups`; an unknown group, an empty list, or `vpnGroups` without `exposure = "vpn"` is an error. `"vpn"` needs the VPN (`vpn.enable`; it's an error naming the app otherwise) and, on Kubernetes, cert-manager. It doesn't go with `auth = true` (the login is the gateway's). It works the same with Cilium's gateway (the gateway isn't involved), and without Kubernetes, where the master's Caddy serves the app only to the VPN ([Without Kubernetes](./without-kubernetes.md#the-vpn)). The status page checks the app at its Service, as every app. Devices need the VPN server address in their `AllowedIPs` and the tunnel's DNS ([WireGuard VPN](./wireguard.md#vpn-only-apps)).

**What it doesn't do.** The allow-list is by address, so every device on your LAN reaches lan apps, guests included: it's not a login (`auth = true` and SSO are), nor network isolation. It's refused where the address can't be trusted: with the tunnel (`tunnel.enable`: everything through it arrives from the master's own address, so set your apps to `"public"` or `"none"`; Pi-hole's and Grafana's own pages are then reachable through the tunnel too, behind their passwords). IPv6: the gateway's addresses are IPv4 (k3s and MetalLB are set up single-stack), and [natively](./glossary.md#native) Caddy refuses lan apps to any IPv6 client but the machine itself (`::1`), so a node's global IPv6 address doesn't open them. Exposing an app publicly also needs port 443 forwarded to `nginxIp` and some thought about its login.

**Public DNS.** With Cloudflare, public apps get a record at your public IP, kept by the DDNS job (with `vpn.<domain>` and your `cloudflare.ddns.records`, which win for a name you list yourself); lan apps get none. Before this, nixlab published no record for any app. Cloudflare's ExternalDNS publishes only objects you annotate `nixlab/public: "true"` yourself (nixlab's routes never are: their records would point at the gateway's LAN address).

VPN peers in the `admin` group reach lan apps; for other groups, add `vars.nginxIp` (and `lanGatewayIp` with Cilium's gateway) to the group's `allowedNetworks` and to the peer's `AllowedIPs` (see [WireGuard VPN](./wireguard.md#access-groups)).

### Apps are isolated from each other

**In short.** Each app's namespace lets in its own pods, the gateway (if it has a route), the VPN (vpn apps), the status page and monitoring, and nothing else. What the [render](./glossary.md#render) shows must get in is let in **automatically**: the Kubernetes API server, for a chart's webhook, and anyone, for a LoadBalancer or NodePort Service with `externalTrafficPolicy` Cluster. For one app to call another, say so on the caller, once: `calls = [ "postgres" ];` (`apps.<name>.calls` in `vars.nix`), or on the callee: `allowFrom = [ "homepage" ];`, both by app name. `isolation = false` turns it off for one app. `nixlab status --offline` shows each namespace's isolation and who gets in, and `nixlab status` how many connections it refused in the last hour.

`exposure` decides who reaches an app from outside the cluster. Inside it, each app's namespace lets in only what needs it, so an app that's broken into can't move on to your other apps or their databases. Every namespace an app helper renders an app in (`webApp`, `app` and `composeApp` on Kubernetes, `chartApp`, `database`, catalog apps on Kubernetes, nixlab's own status page and login) gets a NetworkPolicy, `nixlab-isolation-<app>`, that selects all its pods and lets in only:

| From | When |
|---|---|
| pods in the same namespace | always: the app, its database, sidecars, a chart's other components, its backup jobs |
| the gateway's namespace (`gateway-system`: Traefik) | the gateway routes the app (`"lan"` or `"public"`) |
| the edge proxy (HAProxy, in `gateway-system`), to a Service's pods on its port | an `edge.tcp` port forwards to that Service (`<service>.<namespace>.svc.cluster.local:<port>`; its whole namespace if the render doesn't have the Service) |
| Cilium's gateway (`ingress.implementation = "cilium"`) | the same; its proxy (Envoy) isn't a pod, so a CiliumNetworkPolicy, `nixlab-isolation-<app>-gateway`, lets in Cilium's `ingress` identity |
| the VPN's namespace (`wireguard-system`: its Caddy) | `exposure = "vpn"` |
| the status page (`status`) | it's on (`statusPage.enable`) and the app has a route |
| monitoring (`monitoring`) | it's on (`monitoring.enable`): Prometheus scrapes what a chart or you monitor (not databases) |
| the apps (their namespace) or namespaces in `allowFrom` | you name them |
| the apps whose `calls` name it | they name it |
| the nodes, to a webhook's pods on its port | automatic: a ValidatingWebhookConfiguration, MutatingWebhookConfiguration, APIService or CRD conversion webhook in the render points at a Service in the namespace |
| anyone, to a LoadBalancer's pods on its ports | automatic: a LoadBalancer or NodePort Service there with `externalTrafficPolicy` Cluster (the default) |

**One app calling another.** Write it on the caller, where the dependency is (its settings already name the other's address):

```nix
nixlab.webApp {
  name = "paperless";
  # ...
  calls = [ "paperless-db" "redis" ]; # each lets paperless' namespace in
}
```

or on the called app, for callers you don't write yourself: `allowFrom = [ "homepage" ];` (the homepage widget queries its API). Both take app names (an app's namespace is its name unless it sets `namespace`); `allowFrom` also takes namespaces. A name that's neither an app nor a namespace of your [lab](./glossary.md#lab) stops the render, with the apps there are. In `vars.nix`, for a catalog app: `apps.<name>.calls` and `apps.<name>.allowFrom`.

**What's let in automatically**, each as a policy of its own next to its Service (`nixlab-isolation-webhook-<service>`, `nixlab-isolation-lb-<service>`, annotated `nixlab.dev/allows` with why), selecting that Service's pods, on its target ports only, so charts work as they come, in their own isolated namespace:

- **Webhooks.** The API server runs on the masters, outside any pod, and calls a chart's admission (or conversion) webhook from there. With flannel a pod on another node sees the master's flannel address, which is in the pod network, so the policy lets in the LAN and the pod network on that port (k3s' kube-router can't tell nodes' flannel addresses from pods': pods may reach that port too). With Cilium a CiliumNetworkPolicy lets in the `kube-apiserver`, `remote-node` and `host` identities (Cilium's ipBlocks don't select nodes).
- **LoadBalancer and NodePort Services with `externalTrafficPolicy` Cluster.** Such a Service is reachable by anyone who reaches its address, and traffic arriving through another node carries that node's address, not the client's: no policy can tell the two apart, so its ports are open to anyone (pods included; with Cilium, the `all` entity). That's what the Service already means: keep it off the LAN if that's too much. `externalTrafficPolicy: Local` keeps the clients' addresses and gets nothing automatically: let its clients in with a policy of your own in `extraResources`.

- **The namespace is the unit.** Policies add up: apps sharing a namespace (an app and its `database`) reach each other, and what one of them lets in reaches all of them.
- **Not affected.** The kubelet's health checks come from the node itself, which both network stacks let through whatever the policies say (k3s' kube-router with flannel: its "from local node" rule; Cilium: `allow-localhost`, on by default). Native apps have no pods to isolate (only the gateway reaches their ports). Single sign-on goes from the app to Dex (in the VPN's namespace, which isn't isolated).
- **Not restricted yet: outgoing traffic.** Apps still reach anything (DNS, the internet, your S3, other apps' namespaces that let them in); default-deny egress is a coming step.
- **Something else must reach the app** (a node's host-network process on another node, a LoadBalancer with `Local`): add a NetworkPolicy of your own in `extraResources`, or `isolation = false` (`apps.<name>.isolation = false`) opens the app's namespace to every pod and node. `networkPolicies.enable = false` in `vars.nix` turns the policies off for the whole lab.
- **Enforced by** k3s' network policy controller (kube-router) with flannel, by Cilium itself with Cilium (`network.stack`): both are on by default, nothing to set up.

**Seeing what's allowed, and what's refused.** `nixlab status --offline` ends with a table of every app namespace: its apps, isolation on or off, and who gets in (the gateway, the VPN, the status page, monitoring, apps by name, the automatic allows). A connection the policies refuse times out (the packet is dropped, not answered). With flannel, every refused connection is in the journal of the node running the pod that refused it: `journalctl -t ulogd` (one line per packet, `SRC=` the caller's address, `DST=` and `DPT=` the pod and port; at most 10 a minute per pod; lines starting `DROP by policy` are kube-router's notes per policy, written also for packets another policy then lets in, not refusals), and `nixlab status` counts the last hour's per node. With Cilium, its agent on that node shows them: `kubectl -n kube-system exec <the cilium pod on that node> -- hubble observe --verdict DROPPED` (or `cilium-dbg monitor --type drop`); with monitoring on, `nixlab status` shows each node's count since its agent started, and `NetworkPolicyDrops` alerts when a node keeps refusing ([Alerts Reference](./alerts.md#isolation)).

## Requiring a login

`auth = true;` puts an app behind a login: only the people you list get in, after logging in with GitHub, Google or another OIDC [provider](./glossary.md#provider). Use it for an app you expose on the internet that has no login of its own, or a weak one.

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

Logging in once covers every app behind the login: the session cookie is for the whole domain (`.<domain>`), so your browser sends it to every app at `<something>.<domain>`, including apps without `auth = true`. It has to be: the login at `login.<domain>` sets the cookie, and each app's host must send it back for the gateway to let you in. The cookie is encrypted and HTTP-only, but an app on your domain that you don't trust could read the requests it gets, cookie included, so put apps you don't trust on another domain. Only `allowedEmails` get in: any other account the provider knows is turned away. The app gets the person's email in the `X-Auth-Request-Email` header. This works with Traefik, the default gateway, and natively (`runtime = "native"`, with or without Kubernetes): next to Kubernetes a native app's route goes through Traefik's login like any app's; without Kubernetes, Caddy on the gateway's node asks the same login (oauth2-proxy there, with the same provider, Secret and `allowedEmails`) before the app. If the login is down, protected apps are unreachable, never open.

## A status page for your apps

`statusPage.enable = true;` in `vars.nix` runs [Gatus](https://github.com/TwiN/gatus) at `https://status.<domain>`, with a monitor per app. You don't list them: each app with a route (`webApp`, `app`, `chartApp`, `composeApp`, native apps) gets one, checked every minute from inside the cluster, through its Service. The page groups them by namespace (apps sharing a namespace are shown together) and lists them by host, the same with or without Kubernetes.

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

nixlab tests the pod it generates, but not a live VPN connection, which needs a provider account. Check the first time with `kubectl -n <app> logs deploy/<app> -c vpn`.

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

Not supported, each with an error saying what to do instead:
- **bind mounts** (`./data:/data`): use a named volume, so the data is backed up;
- **`build`:** push the image to a registry first;
- **`env_file`:** put values in `environment`, and passwords in `secretEnv` (any `webApp` setting works here too);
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
- **a route:** `https://<name>.<domain>` with a certificate and a DNS name. The gateway reaches a native app at the node's address, so the node needs `address` in `vars.nix`. The port stays closed to your LAN: it accepts the nodes' fixed addresses only (the gateway on another node comes from that node's address), so give every node its `address`: a gateway pod on a node without one can't reach the app.
- **its data kept:** across reboots on a native app (the root is wiped at boot).
- **backups:** with `backups.apps.enable`, to the same S3 target and the same repositories as on Kubernetes (one per `state` path, its volume's: `<namespace>-<name>-<path as name>`), so switching `runtime` takes its data along ([how](./catalog-entries.md#switching-an-app-between-kubernetes-and-native)). A native app stops while it's backed up, so its files are copied at rest; one with `stateOn = "nas"` isn't backed up (the NAS's snapshots keep it).
- **its Secrets:** `secretEnv.API_KEY = { secret = "myapp-credentials"; key = "api-key"; }` reads the same `secrets/k8s/` files either way.
- **an alert:** with monitoring on, `NixlabNativeAppDown` fires if a native app stops running.

**Data on the NAS:** with the [NAS](./nas.md) on, `stateOn = "nas";` keeps a native app's `state` on it instead of on its node. The NAS keeps a dataset per app (`tank/apps/<app>`, with its snapshots) and the node mounts it over NFS. Moving the app to another node is then just changing `node`, with no copy. The trade-off: the app needs the NAS up, and the NAS's disks and snapshots protect the data instead of restic.

Catalog apps choose the same way, with `apps.<name>.runtime` (by default Kubernetes when the lab runs it).

**Choosing:**
- **Native:** less memory, NixOS's own modules, and devices such as a Zigbee stick or a GPU without extra setup.
- **Kubernetes:** moves to another node if its node fails. A native app is down while its node is.

**Switching an app:** set its `runtime` (and `node`) and push. With per-app backups to S3, its data goes along: the side it leaves hands it over, the side it reaches takes it before the app starts ([Switching an app between Kubernetes and native](./catalog-entries.md#switching-an-app-between-kubernetes-and-native)). Without them, restore it from a backup yourself. With [GitOps](./glossary.md#gitops), a Kubernetes app's old volume stays until you delete it, because nixlab never prunes volumes.

## Secrets

Declare the Secrets an app needs next to it; they're encrypted in your repo and decrypted in the cluster:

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

Then run `nixlab secrets sync` (it creates `secrets/k8s/myapp/myapp-credentials.yaml`), commit and push. Charts use the Secret the same way, through `valueFrom.secretKeyRef` or a chart's `existingSecret` option; in a plain nixidy module declare it with `nixlab.appSecrets.myapp-credentials = { namespace = "myapp"; keys = { ... }; };`. See [Managing Secrets](./secrets.md#your-apps-secrets).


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
