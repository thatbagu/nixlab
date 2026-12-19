# Built-in apps

The apps nixlab ships, and the App Catalog's (apps.&lt;name&gt;.enable). Your own go in apps/ (see Adding Apps). All of these go in `vars.nix`.

<!-- Generated from modules/vars/options.nix (nix build .#options-doc): don't edit by hand. -->


## `apps`

Apps from nixlab's catalog (docs: App Catalog), each on with apps.&lt;name&gt;.enable = true.

- **`apps.<name>.allowFrom`**: On Kubernetes: the apps (or namespaces) whose pods may connect to this app, besides the gateway, the VPN, the status page and monitoring (apps are isolated from each other: networkPolicies). An unknown name is an error. Default: none.
  <br>*null or (list of string)*, default `null`
- **`apps.<name>.auth`**: A login page in front of the app (vars.nix auth: only people in auth.allowedEmails get in), on Kubernetes or natively. For apps with a login of their own, and not for apps reached by other clients than a browser (e.g. Forgejo: git over HTTPS couldn't get through).
  <br>*boolean*, default `false`
- **`apps.<name>.calls`**: On Kubernetes: the apps this app connects to; each of them lets it in (as if it named this app in its allowFrom), so the dependency is written once, here. An unknown name is an error. Default: none.
  <br>*null or (list of string)*, default `null`
- **`apps.<name>.enable`**: Run this catalog app.
  <br>*boolean*, default `false`
- **`apps.<name>.exposure`**: Who can reach it: "public" (anyone; a public DNS record with Cloudflare), "lan" (your LAN and the VPN, by client address), "vpn" (only VPN users, through the VPN: needs vpn.enable), "none" (no route). Default: the catalog entry's (most are "lan"), or "public" for a host under one of edge.domains.
  <br>*null or one of "public", "lan", "vpn", "none"*, default `null`
- **`apps.<name>.fresh`**: Switching its runtime doesn't carry its data: each side starts with what it has (its data on the other side stays). Needed to switch an entry whose data can't be carried (move.enable = false); quiets the warning for an app without per-app backups. Default: false (with per-app backups to S3, the side it leaves hands its data over and the side it reaches takes it before the app starts: docs, Switching an app between Kubernetes and native).
  <br>*null or boolean*, default `null`
- **`apps.<name>.handover`**: What its data needs when its runtime changes, over its entry's (the catalog's catalog/handover/&lt;name&gt;.nix): volumes.&lt;volume&gt;.subPath / owner / exclude ({ native; kubernetes; } for the first two), convert, move = { enable = false; reason; }, a chart's claims.&lt;volume&gt;. Docs: Switching an app between Kubernetes and native.
  <br>*null or (attribute set of anything)*, default `null`
- **`apps.<name>.host`**: Where it's reached (default &lt;name&gt;.&lt;domain&gt;).
  <br>*null or string*, default `null`
- **`apps.<name>.isolation`**: On Kubernetes: false lets every pod in the cluster connect to the app's namespace (no isolation), for an app that something unusual must reach. Default: isolated (networkPolicies.enable).
  <br>*null or boolean*, default `null`
- **`apps.<name>.keepOldData`**: When its runtime changes, keep the data on the side it left (and, when it comes back, set it aside in .nixlab-retired-&lt;id&gt;/ next to the data it gets). false: the side it left deletes it once the other side has taken it over. Default: true.
  <br>*null or boolean*, default `null`
- **`apps.<name>.kubernetes`**: Your settings for the app's Kubernetes side of its own (the catalog's Runs column), over its entry's: Helm values for a chart; for an image, nixlab.webApp arguments (env, args, resources, ...). Merged, lists replaced. Warned about when it runs natively, or has no Kubernetes side of its own, where it doesn't apply.
  <br>*attribute set of anything*, default `{ }`
- **`apps.<name>.native`**: Your NixOS settings for the app, over its entry's native side (e.g. services.vaultwarden.config.SMTP_HOST): when it runs natively, and on Kubernetes in its NixOS image (apps.&lt;name&gt;.nixosImage). Warned about when it runs on a Kubernetes side of its own (a chart or an image), where it doesn't apply.
  <br>*attribute set of anything*, default `{ }`
- **`apps.<name>.nixosImage`**: For an app without a Kubernetes deployment of its own (no chart or image: the catalog's Runs column says "NixOS image"): allow it on Kubernetes as a NixOS image, its NixOS configuration booted under systemd in a pod (built on your nodes, its data at the same paths as natively). Without it such an app can't run on Kubernetes: set runtime = "native", or this. Ignored (warned about) for an app with a Kubernetes side of its own.
  <br>*boolean*, default `false`
- **`apps.<name>.node`**: The node it runs on, by hostname (default: natively, the first master; on Kubernetes, wherever it's scheduled).
  <br>*null or string*, default `null`
- **`apps.<name>.runtime`**: How it runs: "kubernetes" (a pod, with failover and replicated storage) or "native" (its NixOS module on a node). Default: kubernetes when the lab runs k3s (kubernetes.enable), else native.
  <br>*null or one of "native", "kubernetes"*, default `null`
- **`apps.<name>.sso`**: Single sign-on for the app, for those with an SSO column in the catalog (docs: SSO): its OIDC client registered with Dex and its login set up. Default: on with sso.enable, on Kubernetes. false: off.
  <br>*null or boolean*, default `null`
- **`apps.<name>.vpnGroups`**: With exposure = "vpn": only the users of these VPN groups (wireguardUsers.&lt;name&gt;.group) get in, everyone else gets 403. Default: every VPN user.
  <br>*null or (list of string)*, default `null`
- **`apps.forgejo`**: forgejo from the catalog: its own settings.
- **`apps.forgejo.mirrors`**: Repositories to keep mirrored, as clone URLs. They're owned by the account "nixlab", whose password is `nixlab secrets get forgejo_admin_account_password`.
  <br>*list of string*, default `[ ]`
- **`apps.jellyfin`**: jellyfin from the catalog: its own settings.
- **`apps.nextcloud`**: nextcloud from the catalog: its own settings.
- **`apps.nextcloud.dataSize`**: The size of its files' volume on Kubernetes.
  <br>*string*, default `"50Gi"`
- **`apps.nextcloud.kubernetesSide`**: Its Kubernetes side, when it runs there: the default, "nixosImage" (its NixOS configuration, as every entry without a Kubernetes side of its own), or "chart" (the official nextcloud/helm chart, opt-in: not proven enough yet to be the default). A runtime switch between the native side and the chart carries its data: its files converted between the two layouts, its database as a dump (docs/nextcloud.md). Changing this setting while Nextcloud runs on Kubernetes isn't a runtime switch: go through native. 
  <br>*one of "nixosImage", "chart"*, default `"nixosImage"`
- **`apps.signal-proxy`**: signal-proxy from the catalog: its own settings.
- **`apps.telegram-proxy`**: telegram-proxy from the catalog: its own settings.
- **`apps.uptime-kuma`**: uptime-kuma from the catalog: its own settings.
- **`apps.vaultwarden`**: vaultwarden from the catalog: its own settings.


## `sso`

Single sign-on (OIDC) at https://auth.&lt;domain&gt;, VPN-only (docs: SSO). More in the [guide](../sso.md).

- **`sso.clients`**: OIDC clients of your own apps: { id; name ? id; redirectURIs; public ? false; namespace ? id; }. One that isn't public gets a generated secret, in the Secret sso-&lt;id&gt; (key client-secret) in its namespace.
  <br>*list of attribute set of anything*, default `[ ]`
- **`sso.enable`**: Run single sign-on.
  <br>*boolean*, default `false`


## `statusPage`

A status page at status.&lt;domain&gt;: a monitor per app, made from your apps (docs: Adding Apps).

- **`statusPage.enable`**: Run the status page (Gatus).
  <br>*boolean*, default `false`
- **`statusPage.exposure`**: Who can reach it: "lan" (your LAN and the VPN), "public" (anyone), "vpn" (only VPN users) or "none" (no route).
  <br>*one of "public", "lan", "vpn", "none"*, default `"lan"`


## `auth`

Logging in to apps with auth = true, at https://login.&lt;domain&gt; (docs: Adding Apps).

- **`auth.allowedEmails`**: Who may get in, by the email their provider vouches for.
  <br>*list of string*, default `[ ]`
- **`auth.oidcIssuer`**: provider = "oidc": the provider's issuer URL.
  <br>*string*, default `""`
- **`auth.provider`**: Who people log in with.
  <br>*one of "github", "google", "oidc"*, default `"github"`


