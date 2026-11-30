# Built-in apps

The apps nixlab ships, and the App Catalog's (apps.&lt;name&gt;.enable). Your own go in apps/ (see Adding Apps). All of these go in `vars.nix`.

<!-- Generated from modules/vars/options.nix (nix build .#options-doc): don't edit by hand. -->


## `apps`

Apps from nixlab's catalog (docs: App Catalog), each on with apps.&lt;name&gt;.enable = true.

- **`apps.<name>.auth`**: A login page in front of the app (vars.nix auth: only people in auth.allowedEmails get in). Kubernetes only. For apps with a login of their own, and not for apps reached by other clients than a browser (e.g. Forgejo: git over HTTPS couldn't get through).
  <br>*boolean*, default `false`
- **`apps.<name>.enable`**: Run this catalog app.
  <br>*boolean*, default `false`
- **`apps.<name>.exposure`**: Who can reach it: "public" (anyone; a public DNS record with Cloudflare), "lan" (your LAN and the VPN, by client address), "vpn" (only VPN users, through the VPN: needs vpn.enable), "none" (no route). Default: the catalog entry's (most are "lan"), or "public" for a host under one of edge.domains.
  <br>*null or one of "public", "lan", "vpn", "none"*, default `null`
- **`apps.<name>.host`**: Where it's reached (default &lt;name&gt;.&lt;domain&gt;).
  <br>*null or string*, default `null`
- **`apps.<name>.nixos`**: NixOS settings for the app's service, over the catalog's (e.g. services.vaultwarden.config.SMTP_HOST): natively on its node, or in its image on Kubernetes.
  <br>*attribute set of anything*, default `{ }`
- **`apps.<name>.node`**: The node it runs on, by hostname (default: natively, the first master; on Kubernetes, wherever it's scheduled).
  <br>*null or string*, default `null`
- **`apps.<name>.runtime`**: How it runs: "kubernetes" (a pod, with failover and replicated storage) or "native" (its NixOS module on a node). Default: kubernetes when the lab runs k3s (kubernetes.enable), else native.
  <br>*null or one of "native", "kubernetes"*, default `null`
- **`apps.<name>.sso`**: Single sign-on for the app, for those with an SSO column in the catalog (docs: SSO): its OIDC client registered with Dex and its login set up. Default: on with sso.enable, on Kubernetes. false: off.
  <br>*null or boolean*, default `null`
- **`apps.<name>.vpnGroups`**: With exposure = "vpn": only the users of these VPN groups (wireguardUsers.&lt;name&gt;.group) get in, everyone else gets 403. Default: every VPN user.
  <br>*null or (list of string)*, default `null`


## `sso`

Single sign-on (OIDC) at https://auth.&lt;domain&gt;, VPN-only (docs: SSO). More in the [guide](../sso.md), including settings not listed here.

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


