# Single Sign-On

With `sso.enable = true`, nixlab runs an OpenID Connect (OIDC) [provider](./glossary.md#provider) at `https://auth.<domain>`. Which one is `sso.provider`: [Dex](https://dexidp.io) (the default), [Authelia](https://www.authelia.com) or [Kanidm](https://kanidm.com). It's standard OIDC, so anything that supports "Log in with OpenID Connect" (Grafana, Argo CD, Immich, Paperless, …) can use it, and the catalog's own apps that support it (Nextcloud, Forgejo, Vaultwarden) register with whichever you pick.

| | Dex (`sso.provider = "dex"`, default) | Authelia (`sso.provider = "authelia"`) | Kanidm (`sso.provider = "kanidm"`) |
|---|---|---|---|
| Signing in | automatic, by your VPN address: no password, no prompt | your own password, plus a second factor you register (TOTP or WebAuthn/passkeys) | your own generated password, plus a required second factor by default (passkey or TOTP; `sso.requireMfa = false` relaxes it) |
| Runs | Kubernetes only, in the VPN pod | Kubernetes, or natively (`kubernetes.enable = false`) | Kubernetes, or natively |
| `apps.<name>.auth` | the generic oauth2-proxy, with a public provider of your own | Authelia's own forward-auth, no second provider to set up | the generic oauth2-proxy (Kanidm has no forward-auth of its own) |
| Catalog apps' SSO ([below](#catalog-apps)) | Kubernetes only | Kubernetes, or natively too | Kubernetes, or natively too |
| Admin UI | none (its config is files) | none (its config is files too) | none (a self-service WebUI for your own credentials; administration is its CLI) |

**Default: Dex**, for zero-click login over the VPN with nothing to set up. **Pick Authelia** for a password and a second factor of your own, to run without Kubernetes, or to protect `apps.<name>.auth` apps without a public identity provider. **Pick Kanidm** for the same reasons as Authelia, with passkeys as a first-class credential rather than a second factor (below, Limits) - Kanidm never accepts a client secret you (or nixlab) choose, so every OIDC client of its own is public (PKCE). Switching is config only: change `sso.provider` and deploy (below).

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

It needs the VPN (`vpn.enable`) and certificates (`certManager.enable`), which are on by default. Commit and push: the client secrets (each app's, in `sso-<id>`, and Dex's copy, in `dex-client-<id>`) are generated by the [render](./glossary.md#render) workflow before it renders ([Generated Secrets appear by themselves](./secrets.md#generated-secrets-appear-by-themselves)), or now with `nixlab secrets sync`.

Without Cloudflare (internal CA), the catalog's apps are set up to trust the internal CA for talking to Dex. Your devices need to trust it too, as for every nixlab certificate (see [Services: cert-manager](./services.md#cert-manager)).

## Catalog apps

Catalog apps with "yes" in the SSO column of the [App Catalog](./catalog.md) are set up by nixlab: with `sso.enable` and the app on Kubernetes, nixlab registers the app with Dex (client id: the app's name; redirect URIs at the app's host), generates its client secret (on your next push, or with `nixlab secrets sync`) and configures the app with the issuer, its client id and the secret. To leave an app out:

```nix
apps.forgejo.sso = false;
```

| App | What you get |
|---|---|
| Nextcloud | "Log in with VPN" on its login page ([user_oidc](https://github.com/nextcloud/user_oidc), set up at every start). A VPN user signing in for the first time gets an account; its id is a hash of the provider and their name (user_oidc's `unique-uid`), shown with their name, so it's never an existing account: a VPN user named `admin` doesn't get Nextcloud's admin. The admin account keeps its password login. See [Nextcloud](./nextcloud.md#single-sign-on). |
| Forgejo | "Sign in with VPN" on its login page. A VPN user signing in for the first time gets an account named after them. With sign-ups off (the default) that's the only way to get one besides the admin making it: Forgejo's own sign-up form stays off (`ALLOW_ONLY_EXTERNAL_REGISTRATION`). An existing account with the same name has to sign in with its password once to link it (so a VPN user named `nixlab` can't take over nixlab's admin account). |
| Vaultwarden | "Use single sign-on" on its login page (Vaultwarden 1.35's SSO). Your master password is still asked for, since it encrypts your vault. New accounts still follow its sign-up setting (off by default; or an invitation): SSO doesn't open sign-ups. |

How it's set up, for adding one: the entry's `meta.sso.redirectPaths` are its callback paths, and its NixOS module gets `app.sso = { issuer; clientId; secretFile; caFile; }` on either runtime. On Kubernetes, `secretFile` is the Secret `sso-<app>`, mounted into the app's pod. Natively, it's the same secret, sops-nix's own copy on the app's node (`/run/secrets/...`, never the Nix store) - the same credential either way, read through a systemd credential (`LoadCredential`). `caFile` is the CA bundle that trusts the provider's certificate (null with a public certificate: Let's Encrypt, or Cloudflare's own), for apps that don't read `SSL_CERT_FILE` (Nextcloud); natively that's the native gateway's own internal CA (`./caddy`'s root certificate), trusted for an app on the gateway's node (every native app's default).

Catalog SSO needs a provider that runs where the app does: on Kubernetes, always; natively, only with a provider that has its own native deployment (`sso.provider = "authelia"` or `"kanidm"`; Dex is Kubernetes only, it never leaves the VPN pod). An app with `runtime = "native"` while the lab runs Kubernetes still gets none (`apps.<name>.sso = true` there is refused: the provider itself only ever deploys on Kubernetes then) - switch it to Kubernetes, or remove the setting.

## The platform's web UIs

Longhorn's, Prometheus' and Alertmanager's UIs have no login of their own. With single sign-on they're on your LAN behind nixlab's login (`https://admin-login.<domain>`, oauth2-proxy as a client of Dex), which lets in the `admin` group's VPN users only. Open one over the VPN once and you're signed in; the session cookie then works from the LAN too. See [Services: the platform's web UIs](./services.md#the-platforms-web-uis).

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

A client is either `public = true` (no secret: an app that signs in with PKCE, or a CLI) or gets a **generated client secret**. nixlab puts it in the Secret `sso-<id>`, key `client-secret`, in the client's `namespace` (default: its `id`), and gives Dex its own copy (`dex-client-<id>` in the VPN's namespace; in [labs](./glossary.md#lab) from before, a key of `wireguard-secrets`). The render workflow generates it when you push (or `nixlab secrets sync`). Your app reads it like any Secret, e.g. with `nixlab.webApp`'s `secretEnv`:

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

With Cloudflare, that certificate is Let's Encrypt's, which every app trusts. Without (internal CA), apps must trust nixlab's CA: the catalog apps are set up for it (a catalog app's pod gets `SSL_CERT_FILE` pointing at its [image's](./glossary.md#image) CA bundle plus the internal CA; Nextcloud reads that bundle through its own setting). Your own apps need the same: the CA is `ca.crt` of any certificate from the issuer (see [Services: cert-manager](./services.md#cert-manager)).

## Authelia

With `sso.provider = "authelia"`, the same VPN users (`wireguardUsers`) sign in with a password of their own, generated by nixlab and never in git (`nixlab secrets sync`): fetch it with `kubectl -n authelia get secret authelia -o jsonpath='{.data.password-<identity>}' | base64 -d` (natively, it's decrypted to disk like any other secret). From Authelia's own portal (`https://auth.<domain>`) you can register a second factor, TOTP or a WebAuthn security key or passkey - optional, not required to sign in.

Unlike Dex, Authelia runs without Kubernetes too (`kubernetes.enable = false`, nixpkgs' `services.authelia`), on the gateway's node. Its own forward-auth endpoint also protects `apps.<name>.auth` apps directly: with `sso.provider = "authelia"` and `sso.enable = true`, those apps no longer need the generic oauth2-proxy or a public identity provider of your own (`auth.provider`, `auth.allowedEmails` go unused).

Its data (sessions, WebAuthn credentials, the OIDC issuer's own key) is SQLite on a volume, backed up like any app's. There's no SMTP wired in yet, so notifications it would otherwise email (password resets, a new second-factor device) go nowhere a browser can reach: a known limit, for now.

## Kanidm

With `sso.provider = "kanidm"`, the same VPN users (`wireguardUsers`) sign in with a generated password (`nixlab secrets sync`, never pushed into Kanidm directly: it recovers its own built-in `idm_admin` account's password offline, but gives every other account's the same way a person would themselves, through a one-time reset link it issues). From its own portal (`https://auth.<domain>`) you add a passkey (WebAuthn) or TOTP: unlike Authelia's, not only a second factor - Kanidm treats a passkey as a complete credential of its own.

**MFA is required by default**: signing in needs a passkey or TOTP registered, on top of the password (Kanidm's own `credential_type_minimum = mfa`, never weakened any other way). `sso.requireMfa = false` drops that to a password alone (`credential_type_minimum = any`) - the test lab turns it off so its fixtures can sign in without registering one; a real lab should leave it on.

Kanidm runs without Kubernetes too (`kubernetes.enable = false`, nixpkgs' `services.kanidm`), on the gateway's node. It refuses plain HTTP on its own listener, unlike Dex's and Authelia's: a certificate of its own (cert-manager's, on Kubernetes; self-generated, natively) sits behind a small Caddy proxy in front of it. It has no forward-auth endpoint of its own, so `apps.<name>.auth` keeps the generic oauth2-proxy (`auth.provider`, `auth.allowedEmails`), the same as with Dex.

Every OIDC client is public (PKCE, no secret), whatever `sso.clients` asks for: Kanidm never accepts an admin-supplied secret, for an account's password or a client's own (only its own, self-service reset link, for a password; `show-basic-secret` only ever reads one it generated itself, for a client - a known limit, below).

## Limits

- **Dex: only VPN users can sign in,** with no password. That's by design: nixlab's data is VPN-only.
- **Dex: sessions live in its memory,** so when the VPN pod restarts, apps send you back to Dex once. That's invisible on the VPN, because you're signed in again automatically.
- **No groups yet:** apps see your user name, not your VPN group.
- **Dex is Kubernetes only.** It runs in the VPN pod, so there's no Dex without Kubernetes (`kubernetes.enable = false`); pick Authelia or Kanidm for that, including for catalog apps' single sign-on (the SSO column), which now works natively too with either. (A login in front of an app, `auth = true`, has always worked natively, with any provider.)
- **Natively, with a self-signed (internal) certificate, an app on another node than the gateway's doesn't trust Authelia's or Kanidm's certificate yet:** `caFile` assumes the app runs on the gateway's node (every native app's default). Pin the gateway and the app to the same node, or turn on `cloudflare.enable` for a public certificate.
- **Kanidm never accepts a client secret**, so a catalog app that needs a confidential client (one that isn't `public`) still gets a generated one from nixlab, but Kanidm itself never reads it: that app's own OIDC login works with Dex and Authelia, not yet with Kanidm.
- **Kanidm shows a one-time consent prompt for every client**, including public ones (it can't be disabled for those): a browser sees it once, after signing in; a script following the authorization code flow has to permit it too (its own token in the response, when it hasn't already).
