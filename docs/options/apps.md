# Built-in apps

The apps nixlab ships, and the App Catalog's (apps.&lt;name&gt;.enable). Your own go in apps/ (see Adding Apps). All of these go in `vars.nix`.

<!-- Generated from modules/vars/options.nix (nix build .#options-doc): don't edit by hand. -->


<a id="apps"></a>
## `apps`

Apps from nixlab's catalog (docs: App Catalog), each on with apps.&lt;name&gt;.enable = true.

<a id="apps.<name>.allowFrom"></a>
- **`apps.<name>.allowFrom`**: On Kubernetes: the apps (or namespaces) whose pods may connect to this app, besides the gateway, the VPN, the status page and monitoring (apps are isolated from each other: networkPolicies). An unknown name is an error. Default: none.
  <br>*null or (list of string)*, default `null`
<a id="apps.<name>.auth"></a>
- **`apps.<name>.auth`**: A login page in front of the app (vars.nix auth: only people in auth.allowedEmails get in), on Kubernetes or natively. For apps with a login of their own, and not for apps reached by other clients than a browser (e.g. Forgejo: git over HTTPS couldn't get through).
  <br>*boolean*, default `false`
<a id="apps.<name>.calls"></a>
- **`apps.<name>.calls`**: On Kubernetes: the apps this app connects to; each of them lets it in (as if it named this app in its allowFrom), so the dependency is written once, here. An unknown name is an error. Default: none.
  <br>*null or (list of string)*, default `null`
<a id="apps.<name>.enable"></a>
- **`apps.<name>.enable`**: Run this catalog app.
  <br>*boolean*, default `false`
<a id="apps.<name>.exposure"></a>
- **`apps.<name>.exposure`**: Who can reach it: "public" (anyone; a public DNS record with Cloudflare), "lan" (your LAN and the VPN, by client address), "vpn" (only VPN users, through the VPN: needs vpn.enable), "none" (no route). Default: the catalog entry's (most are "lan"), or "public" for a host under one of edge.domains.
  <br>*null or one of "public", "lan", "vpn", "none"*, default `null`
<a id="apps.<name>.fresh"></a>
- **`apps.<name>.fresh`**: Switching its runtime doesn't carry its data: each side starts with what it has (its data on the other side stays). Needed to switch an entry whose data can't be carried (move.enable = false); quiets the warning for an app without per-app backups. Default: false (with per-app backups to S3, the side it leaves hands its data over and the side it reaches takes it before the app starts: docs, Switching an app between Kubernetes and native).
  <br>*null or boolean*, default `null`
<a id="apps.<name>.handover"></a>
- **`apps.<name>.handover`**: What its data needs when its runtime changes, over its entry's (the catalog's catalog/handover/&lt;name&gt;.nix): volumes.&lt;volume&gt;.subPath / owner / exclude ({ native; kubernetes; } for the first two), convert, move = { enable = false; reason; }, a chart's claims.&lt;volume&gt;. Docs: Switching an app between Kubernetes and native.
  <br>*null or (attribute set of anything)*, default `null`
<a id="apps.<name>.host"></a>
- **`apps.<name>.host`**: Where it's reached (default &lt;name&gt;.&lt;domain&gt;).
  <br>*null or string*, default `null`
<a id="apps.<name>.isolation"></a>
- **`apps.<name>.isolation`**: On Kubernetes: false lets every pod in the cluster connect to the app's namespace (no isolation), for an app that something unusual must reach. Default: isolated (networkPolicies.enable).
  <br>*null or boolean*, default `null`
<a id="apps.<name>.keepOldData"></a>
- **`apps.<name>.keepOldData`**: When its runtime changes, keep the data on the side it left (and, when it comes back, set it aside in .nixlab-retired-&lt;id&gt;/ next to the data it gets). false: the side it left deletes it once the other side has taken it over. Default: true.
  <br>*null or boolean*, default `null`
<a id="apps.<name>.kubernetes"></a>
- **`apps.<name>.kubernetes`**: Your settings for the app's Kubernetes side of its own (the catalog's Runs column), over its entry's: Helm values for a chart; for an image, nixlab.webApp arguments (env, args, resources, ...). Merged, lists replaced. Warned about when it runs natively, or has no Kubernetes side of its own, where it doesn't apply.
  <br>*attribute set of anything*, default `{ }`
<a id="apps.<name>.native"></a>
- **`apps.<name>.native`**: Your NixOS settings for the app, over its entry's native side (e.g. services.vaultwarden.config.SMTP_HOST): when it runs natively, and on Kubernetes in its NixOS image (apps.&lt;name&gt;.nixosImage). Warned about when it runs on a Kubernetes side of its own (a chart or an image), where it doesn't apply.
  <br>*attribute set of anything*, default `{ }`
<a id="apps.<name>.nixosImage"></a>
- **`apps.<name>.nixosImage`**: For an app without a Kubernetes deployment of its own (no chart or image: the catalog's Runs column says "NixOS image"): allow it on Kubernetes as a NixOS image, its NixOS configuration booted under systemd in a pod (built on your nodes, its data at the same paths as natively). Without it such an app can't run on Kubernetes: set runtime = "native", or this. Ignored (warned about) for an app with a Kubernetes side of its own.
  <br>*boolean*, default `false`
<a id="apps.<name>.node"></a>
- **`apps.<name>.node`**: The node it runs on, by hostname (default: natively, the first master; on Kubernetes, wherever it's scheduled).
  <br>*null or string*, default `null`
<a id="apps.<name>.runtime"></a>
- **`apps.<name>.runtime`**: How it runs: "kubernetes" (a pod, with failover and replicated storage) or "native" (its NixOS module on a node). Default: kubernetes when the lab runs k3s (kubernetes.enable), else native.
  <br>*null or one of "native", "kubernetes"*, default `null`
<a id="apps.<name>.sso"></a>
- **`apps.<name>.sso`**: Single sign-on for the app, for those with an SSO column in the catalog (docs: SSO): its OIDC client registered with Dex and its login set up. Default: on with sso.enable, on Kubernetes. false: off.
  <br>*null or boolean*, default `null`
<a id="apps.<name>.vpnGroups"></a>
- **`apps.<name>.vpnGroups`**: With exposure = "vpn": only the users of these VPN groups (wireguardUsers.&lt;name&gt;.group) get in, everyone else gets 403. Default: every VPN user.
  <br>*null or (list of string)*, default `null`
<a id="apps.audiobookshelf"></a>
- **`apps.audiobookshelf`**: audiobookshelf from the catalog: its own settings.
<a id="apps.forgejo"></a>
- **`apps.forgejo`**: forgejo from the catalog: its own settings.
<a id="apps.forgejo.mirrors"></a>
- **`apps.forgejo.mirrors`**: Repositories to keep mirrored, as clone URLs. They're owned by the account "nixlab", whose password is `nixlab secrets get forgejo_admin_account_password`.
  <br>*list of string*, default `[ ]`
<a id="apps.home-assistant"></a>
- **`apps.home-assistant`**: home-assistant from the catalog: its own settings.
<a id="apps.immich"></a>
- **`apps.immich`**: immich from the catalog: its own settings.
<a id="apps.immich.kubernetesSide"></a>
- **`apps.immich.kubernetesSide`**: Its Kubernetes side, when it runs there: the default, "nixosImage" (its NixOS configuration, as every entry without a Kubernetes side of its own), or "chart" (the official immich-app/immich-charts chart, opt-in: its database can't be carried to or from native yet, docs/catalog-entries.md). Changing this setting while Immich runs on Kubernetes isn't a runtime switch: go through native.
  <br>*one of "nixosImage", "chart"*, default `"nixosImage"`
<a id="apps.immich.librarySize"></a>
- **`apps.immich.librarySize`**: The size of its library (photos and videos) on Kubernetes.
  <br>*string*, default `"100Gi"`
<a id="apps.jellyfin"></a>
- **`apps.jellyfin`**: jellyfin from the catalog: its own settings.
<a id="apps.navidrome"></a>
- **`apps.navidrome`**: navidrome from the catalog: its own settings.
<a id="apps.nextcloud"></a>
- **`apps.nextcloud`**: nextcloud from the catalog: its own settings.
<a id="apps.nextcloud.dataSize"></a>
- **`apps.nextcloud.dataSize`**: The size of its files' volume on Kubernetes.
  <br>*string*, default `"50Gi"`
<a id="apps.nextcloud.kubernetesSide"></a>
- **`apps.nextcloud.kubernetesSide`**: Its Kubernetes side, when it runs there: the default, "nixosImage" (its NixOS configuration, as every entry without a Kubernetes side of its own), or "chart" (the official nextcloud/helm chart, opt-in: not proven enough yet to be the default). A runtime switch between the native side and the chart carries its data: its files converted between the two layouts, its database as a dump (docs/nextcloud.md). Changing this setting while Nextcloud runs on Kubernetes isn't a runtime switch: go through native.
  <br>*one of "nixosImage", "chart"*, default `"nixosImage"`
<a id="apps.signal-proxy"></a>
- **`apps.signal-proxy`**: signal-proxy from the catalog: its own settings.
<a id="apps.telegram-proxy"></a>
- **`apps.telegram-proxy`**: telegram-proxy from the catalog: its own settings.
<a id="apps.uptime-kuma"></a>
- **`apps.uptime-kuma`**: uptime-kuma from the catalog: its own settings.
<a id="apps.vaultwarden"></a>
- **`apps.vaultwarden`**: vaultwarden from the catalog: its own settings.


<a id="sso"></a>
## `sso`

Single sign-on (OIDC) at https://auth.&lt;domain&gt; (docs: SSO). More in the [guide](../sso.md).

<a id="sso.clients"></a>
- **`sso.clients`**: OIDC clients of your own apps: { id; name ? id; redirectURIs; public ? false; namespace ? id; }. One that isn't public gets a generated secret, in the Secret sso-&lt;id&gt; (key client-secret) in its namespace.
  <br>*list of attribute set of anything*, default `[ ]`
<a id="sso.enable"></a>
- **`sso.enable`**: Run single sign-on.
  <br>*boolean*, default `false`
<a id="sso.provider"></a>
- **`sso.provider`**: Which identity provider: Dex (automatic login over the VPN, no password, Kubernetes only), Authelia (your own password and a second factor, MFA and passkeys; Kubernetes or native) or Kanidm (the same, with passkeys as a credential of their own, every OIDC client public). Switching is config only (docs/choices.md, Login). See modules/core/sso/.
  <br>*one of "authelia", "dex", "kanidm"*, default `"dex"`
<a id="sso.requireMfa"></a>
- **`sso.requireMfa`**: Kanidm only (sso.provider = "kanidm"): require a second factor (passkey or TOTP), not a password alone, to sign in (its own credential_type_minimum = "mfa"). false relaxes it to a password alone ("any") - the test lab's own relaxation; leave it on for a real lab.
  <br>*boolean*, default `true`


<a id="statusPage"></a>
## `statusPage`

A status page at status.&lt;domain&gt;: a monitor per app, made from your apps (docs: Adding Apps).

<a id="statusPage.enable"></a>
- **`statusPage.enable`**: Run the status page (Gatus).
  <br>*boolean*, default `false`
<a id="statusPage.exposure"></a>
- **`statusPage.exposure`**: Who can reach it: "lan" (your LAN and the VPN), "public" (anyone), "vpn" (only VPN users) or "none" (no route).
  <br>*one of "public", "lan", "vpn", "none"*, default `"lan"`


<a id="auth"></a>
## `auth`

Logging in to apps with auth = true, at https://login.&lt;domain&gt; (docs: Adding Apps).

<a id="auth.allowedEmails"></a>
- **`auth.allowedEmails`**: Who may get in, by the email their provider vouches for.
  <br>*list of string*, default `[ ]`
<a id="auth.oidcIssuer"></a>
- **`auth.oidcIssuer`**: provider = "oidc": the provider's issuer URL.
  <br>*string*, default `""`
<a id="auth.provider"></a>
- **`auth.provider`**: Who people log in with.
  <br>*one of "github", "google", "oidc"*, default `"github"`


