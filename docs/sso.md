# Single Sign-On

With `sso.enable = true`, nixlab runs an OpenID Connect (OIDC) provider, [Dex](https://dexidp.io), at `https://auth.<domain>`. Over the VPN you're **signed in automatically**, with no password and no prompt, in the catalog apps that support it (Nextcloud, Forgejo, Vaultwarden) and in every app you register. It's standard OIDC, so anything that supports "Log in with OpenID Connect" (Grafana, Argo CD, Immich, Paperless, …) can use it.

## How you get signed in

```mermaid
sequenceDiagram
    participant B as Your browser (on the VPN)
    participant C as Caddy (VPN pod, 10.0.100.1)
    participant D as Dex (same pod, localhost only)
    participant A as Nextcloud / your app
    B->>C: https://nextcloud.<domain>
    C->>A: (proxied)
    A-->>B: redirect to auth.<domain>
    B->>C: https://auth.<domain>/auth
    Note over C: request from 10.0.100.2 = alice<br/>sets X-Remote-User: alice
    C->>D: (proxied, with the header)
    D-->>B: redirect back with a code for alice
    B->>A: code
    A->>D: exchange the code (server to server)
    D-->>A: ID token: alice
    A-->>B: signed in as alice
```

- **Caddy knows who you are by your VPN address:** every VPN user has a fixed address in `vars.nix`, and WireGuard's keys guarantee nobody else can use it.
- **Dex trusts only Caddy.** It listens on localhost inside the VPN pod, so nothing else in the cluster or on the network can reach it. Caddy strips `X-Remote-User` from every incoming request and sets it itself, and only for requests from a known VPN address.
- **Requests from anywhere else get no identity:** apps exchanging codes, or a peer without an entry in `wireguardUsers`. Apps reach Dex for that exchange through the cluster: `auth.<domain>` resolves to the VPN pod inside the cluster.
- **Your identity** is your VPN user's `ssoUser`, or its name (`wireguardUsers.<name>`) without one. Several devices of one person share it on purpose (below), so every app (Nextcloud, Forgejo, Vaultwarden, your own) sees one person, not one account per device. Your email, for apps that want one, is `<identity>@auth.<domain>`: a valid address, not a mailbox (apps such as Forgejo and Vaultwarden make accounts from it).
- **Every VPN user can sign in**, to every app with single sign-on. To keep an app to some of them, give it `exposure = "vpn"` and `vpnGroups`: the VPN's Caddy then serves it only to those groups' users.

Off the VPN, `auth.<domain>` isn't reachable at all.

```nix
# vars.nix: Anya's phone and laptop, one identity
wireguardUsers = {
  anya-phone = { ip = "10.0.100.11"; ssoUser = "anya"; group = "family"; /* ... */ };
  anya-laptop = { ip = "10.0.100.12"; ssoUser = "anya"; group = "family"; /* ... */ };
};
```

`ssoUser` is lowercase letters, digits, `.`, `_` and `-`. It can't be `admin` or `nixlab`, the local admin accounts apps make (Nextcloud's, Forgejo's); the apps wouldn't hand them over anyway (Nextcloud names accounts from single sign-on by a hash, Forgejo asks an existing account's password before linking), but an identity named like them only confuses.

## Turning it on

```nix
# vars.nix
sso.enable = true;
```

It needs the VPN (`vpn.enable`) and certificates (`certManager.enable`), which are on by default. After turning it on, and whenever you add a client or a catalog app with single sign-on, generate the client secrets (each app's and Dex's copy of it):

```bash
nixlab secrets sync
```

Commit and push.

Without Cloudflare (internal CA), the catalog's apps are set up to trust the internal CA for talking to Dex. Your devices need to trust it too, as for every nixlab certificate (see [Services: cert-manager](./services.md#cert-manager)).

## Catalog apps

Catalog apps with "yes" in the SSO column of the [App Catalog](./catalog.md) are set up by nixlab: with `sso.enable` and the app on Kubernetes, nixlab registers the app with Dex (client id: the app's name; redirect URIs at the app's host), generates its client secret and configures the app with the issuer, its client id and the secret. Run `nixlab secrets sync` after turning one on. To leave an app out:

```nix
apps.forgejo.sso = false;
```

| App | What you get |
|---|---|
| Nextcloud | "Log in with VPN" on its login page ([user_oidc](https://github.com/nextcloud/user_oidc), set up at every start). A VPN user signing in for the first time gets an account; its id is a hash of the provider and their name (user_oidc's `unique-uid`), shown with their name, so it's never an existing account: a VPN user named `admin` doesn't get Nextcloud's admin. The admin account keeps its password login. See [Nextcloud](./nextcloud.md#single-sign-on). |
| Forgejo | "Sign in with VPN" on its login page. A VPN user signing in for the first time gets an account named after them. With sign-ups off (the default) that's the only way to get one besides the admin making it: Forgejo's own sign-up form stays off (`ALLOW_ONLY_EXTERNAL_REGISTRATION`). An existing account with the same name has to sign in with its password once to link it (so a VPN user named `nixlab` can't take over nixlab's admin account). |
| Vaultwarden | "Use single sign-on" on its login page (Vaultwarden 1.35's SSO). Your master password is still asked for, since it encrypts your vault. New accounts still follow its sign-up setting (off by default; or an invitation): SSO doesn't open sign-ups. |

How it's set up, for adding one: the entry's `meta.sso.redirectPaths` are its callback paths, and its NixOS module gets `app.sso = { issuer; clientId; secretFile; caFile; }`, the secret as a file it reads through a systemd credential (`LoadCredential`), as it would natively. On Kubernetes, that file is the Secret `sso-<app>`, mounted into the app's pod. `caFile` is the CA bundle that trusts the internal CA (null with Let's Encrypt), for apps that don't read `SSL_CERT_FILE` (Nextcloud).

Catalog SSO is Kubernetes only: an app with `runtime = "native"` gets none (`apps.<name>.sso = true` there is refused), because Dex is only reachable from inside the cluster and over the VPN.

## Signing in to your own apps

Register an app as a client:

```nix
# vars.nix
sso = {
  enable = true;
  clients = [
    {
      id = "grafana";
      name = "Grafana";
      redirectURIs = [ "https://grafana.<domain>/login/generic_oauth" ];
      # namespace = "grafana"; # where its secret goes (default: the id)
    }
    {
      id = "cli";
      public = true; # no client secret (PKCE)
      redirectURIs = [ "http://localhost:8000" ];
    }
  ];
};
```

A client is either `public = true` (no secret: an app that signs in with PKCE, or a CLI) or gets a **generated client secret**. nixlab puts it in the Secret `sso-<id>`, key `client-secret`, in the client's `namespace` (default: its `id`), and gives Dex its own copy. `nixlab secrets sync` generates it. Your app reads it like any Secret, e.g. with `nixlab.webApp`'s `secretEnv`:

```nix
# apps/grafana.nix
{ nixlab, ... }:
nixlab.webApp {
  name = "grafana";
  # ...
  env.GF_AUTH_GENERIC_OAUTH_CLIENT_ID = "grafana";
  secretEnv.GF_AUTH_GENERIC_OAUTH_CLIENT_SECRET = {
    secret = "sso-grafana";
    key = "client-secret";
  };
}
```

Then point the app at the provider:

| Setting | Value |
|---|---|
| Issuer / discovery | `https://auth.<domain>` (`/.well-known/openid-configuration`) |
| Client ID | the `id` above |
| Client secret | the Secret `sso-<id>`, key `client-secret` (unless `public`) |
| Scopes | `openid profile` (and `email` for an email) |
| User name claim | `name` |

Client ids are lowercase letters, digits and dashes (they name the Secret). The names of catalog apps with single sign-on are taken by their own clients.

## How apps reach the provider

The browser reaches `https://auth.<domain>` over the VPN: Pi-hole answers with the VPN server's address. An app's server-side calls (discovery, exchanging the code) come from its pod, which uses the cluster's DNS: there, a CoreDNS rule rewrites `auth.<domain>` to the VPN pod's in-cluster Service (`wireguard-proxy`), so it reaches the same Caddy, with the same certificate for `auth.<domain>`, and gets no identity. That works for every app in the cluster, yours too.

With Cloudflare, that certificate is Let's Encrypt's, which every app trusts. Without (internal CA), apps must trust nixlab's CA: the catalog apps are set up for it (a catalog app's pod gets `SSL_CERT_FILE` pointing at its image's CA bundle plus the internal CA; Nextcloud reads that bundle through its own setting). Your own apps need the same: the CA is `ca.crt` of any certificate from the issuer (see [Services: cert-manager](./services.md#cert-manager)).

## Limits

- **Only VPN users can sign in.** There's no password login at Dex. That's by design: nixlab's data is VPN-only.
- **Sessions live in Dex's memory,** so when the VPN pod restarts, apps send you back to Dex once. That's invisible on the VPN, because you're signed in again automatically.
- **No groups yet:** apps see your user name, not your VPN group.
- **Kubernetes only.** Dex runs in the VPN pod, so there's no SSO without Kubernetes (`kubernetes.enable = false`) yet, and none for catalog apps running natively next to k3s (`runtime = "native"`). Native apps can't use `auth = true` either: it's refused.
