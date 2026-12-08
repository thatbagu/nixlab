# Platform layers and GitOps

The optional layers of the platform (all on by default) and how manifests reach the cluster. All of these go in `vars.nix`.

<!-- Generated from modules/vars/options.nix (nix build .#options-doc): don't edit by hand. -->

- **`gitRepository`**: This repository's URL: CI renders the manifests into renderedBranch, which the cluster syncs from.
  <br>*string*
- **`renderedBranch`**: The branch the rendered manifests are committed to.
  <br>*string*, default `"k8s-rendered"`
- **`overrides`**: Your changes to nixlab's own apps and nodes, over nixlab's values: overrides.&lt;app&gt;.values (its Helm values), overrides.&lt;app&gt;.releases.&lt;release&gt;, overrides.nixos (every node's NixOS settings). Docs: Configuration, Changing nixlab's apps.
  <br>*attribute set of anything*, default `{ }`

## `kubernetes`

Kubernetes (k3s) on the nodes. Off: every app runs natively, behind a gateway on the master (docs: Without Kubernetes).

- **`kubernetes.enable`**: Run k3s and the platform's Kubernetes layers.
  <br>*boolean*, default `true`


## `gateway`

Without Kubernetes: the gateway (Caddy), which serves every native app at https://&lt;app&gt;.&lt;domain&gt; (docs: Without Kubernetes). More in the [guide](../without-kubernetes.md#placing-the-core-services).

- **`gateway.node`**: Without Kubernetes: the node that runs the gateway (Caddy, with the status page, DDNS and the tunnel's client), by its key in nodes or its hostname (default: the first master). Your router forwards 80 and 443 to it: a node set here needs its fixed address (nodes.&lt;name&gt;.address). Ignored with Kubernetes (k3s schedules it), with a warning.
  <br>*null or string*, default `the first master (by hostname)`


## `gitops`

How the manifests reach the cluster. More in the [guide](../architecture.md#kubernetes-deployment-gitops).

- **`gitops.enable`**: A GitOps controller deploys from the rendered branch. Off: k3s applies nixlab's manifests itself.
  <br>*boolean*, default `profile != "single"`
- **`gitops.engine`**: The GitOps controller: Argo CD (with its web UI) or Flux (lighter, no UI).
  <br>*one of "argocd", "flux"*, default `"argocd"`
- **`gitops.ui`**: Argo CD's web UI at https://argocd.&lt;domain&gt; (on Kubernetes; docs: Services, "The platform's web UIs").
- **`gitops.ui.enable`**: Route it.
  <br>*boolean*, default `true`
- **`gitops.ui.exposure`**: Who can reach it: "lan" (your LAN and the VPN), "vpn" (only VPN users), "public" (anyone) or "none" (no route). Default: "lan" (it has its own login); with the tunnel or Cilium's gateway without lanGatewayIp, "vpn" for the admin group ("none" without the VPN).
  <br>*null or one of "public", "lan", "vpn", "none"*, default `null`
- **`gitops.ui.vpnGroups`**: With exposure = "vpn": only these VPN groups' users get in. Default: [ "admin" ].
  <br>*null or (list of string)*, default `null`


## `metallb`

MetalLB: fixed LAN addresses for services.

- **`metallb.enable`**: Off: k3s' own load balancer (or Cilium's, with network.stack = "cilium"), on the nodes' addresses.
  <br>*boolean*, default `profile != "single" && kubernetes.enable && network.stack != "cilium"`


## `longhorn`

Longhorn: volumes replicated across nodes.

- **`longhorn.autoUpdate`**: With GitOps: the master applies a new Longhorn render (a chart bump, changed settings) by itself, every 10 minutes, but only when it's a safe step: a patch release or exactly one minor version up (never a major change or a downgrade), with every volume healthy or detached and no rebuild or engine upgrade running. Otherwise it holds and says why (the LonghornUpdateHeld alert after a day). Off: Longhorn changes wait for you to sync them (Argo CD's Sync, `flux resume kustomization longhorn`), as before.
  <br>*boolean*, default `true`
- **`longhorn.enable`**: Off: k3s' local-path storage (a volume lives on one node).
  <br>*boolean*, default `profile != "single" && kubernetes.enable`
- **`longhorn.ui`**: Longhorn's web UI (volumes and backups: it can delete them) at https://longhorn.&lt;domain&gt; (on Kubernetes; docs: Services, "The platform's web UIs").
- **`longhorn.ui.enable`**: Route it.
  <br>*boolean*, default `true`
- **`longhorn.ui.exposure`**: Who can reach it: "lan" (your LAN and the VPN), "vpn" (only VPN users), "public" (anyone) or "none" (no route). Default: "lan" behind the login with single sign-on (sso.enable, with Traefik), otherwise "vpn" for the admin group ("none" without the VPN). Never "public" without the login: it has no login of its own.
  <br>*null or one of "public", "lan", "vpn", "none"*, default `null`
- **`longhorn.ui.login`**: Behind nixlab's login (with exposure "lan" or "public"): single sign-on through Dex, letting in the admin group's VPN users (they log in over the VPN once; the session then works on your LAN too). Needs sso.enable and Traefik. Default: on when those are.
  <br>*null or boolean*, default `null`
- **`longhorn.ui.vpnGroups`**: With exposure = "vpn": only these VPN groups' users get in. Default: [ "admin" ].
  <br>*null or (list of string)*, default `null`


## `ingress`

The gateway (Gateway API): https://&lt;app&gt;.&lt;domain&gt;.

- **`ingress.enable`**: Route apps through the gateway.
  <br>*boolean*, default `kubernetes.enable`
- **`ingress.implementation`**: What serves the Gateway API: Traefik, or Cilium's own gateway (needs network.stack = "cilium"; not with the edge proxy). See modules/k8s/platform/core/gateway.nix.
  <br>*one of "traefik", "cilium"*, default `"traefik"`


## `certManager`

cert-manager: TLS certificates.

- **`certManager.caPage`**: With the internal CA (no Cloudflare), on Kubernetes: https://ca.&lt;domain&gt;, the CA's certificate to download (the certificate only, never a key) and how to trust it on your devices. `nixlab ca` fetches it too.
- **`certManager.caPage.enable`**: Serve the page.
  <br>*boolean*, default `true`
- **`certManager.caPage.exposure`**: Who can reach it: "lan", "vpn", "public" or "none". Default: "lan" (with the tunnel or Cilium's gateway without lanGatewayIp, "vpn"; "none" without the VPN).
  <br>*null or one of "public", "lan", "vpn", "none"*, default `null`
- **`certManager.enable`**: Issue certificates (Let's Encrypt with Cloudflare, otherwise an internal CA).
  <br>*boolean*, default `kubernetes.enable`


## `pihole`

Pi-hole: LAN DNS with ad blocking.

- **`pihole.enable`**: Run Pi-hole (off: VPN clients use upstreamDns).
  <br>*boolean*, default `kubernetes.enable`
- **`pihole.node`**: Without Kubernetes: the node that runs Pi-hole, by its key in nodes or its hostname (default: the first master). Your devices and VPN clients use it as their DNS server: it needs its fixed address (nodes.&lt;name&gt;.address). Ignored with Kubernetes (k3s schedules it), with a warning.
  <br>*null or string*, default `the first master (by hostname)`


