# Managing Secrets

> **Day to day,** [Passwords and Keys](./secrets-basics.md) is all you need. This page is how secrets work underneath.

Secrets live in two places in your repo, both encrypted with [age](https://github.com/FiloSottile/age) keys via [SOPS](https://github.com/getsops/sops) and safe to commit. They're two trust levels, each with its own key:

- **`secrets.yaml`**: what the **nodes** need (the k3s token, your login password, the cluster SSH key, the cluster's age key, and with those features the disk passphrase, NAS and UPS passwords, the Tailscale key, every VPN user's private key). Encrypted for your age key, which is also on every node: [sops-nix](https://github.com/Mic92/sops-nix) decrypts it there.
- **`secrets/k8s/<namespace>/<name>.yaml`**: one encrypted Kubernetes Secret manifest per Secret the **cluster** needs (Pi-hole's password, the VPN server's keys, your apps' Secrets, ...). Encrypted for your key and for **the cluster's key**, the only one the cluster ever gets: they're decrypted in the cluster.

You don't edit either by hand: `nixlab secrets` owns `secrets/k8s/` and the values in `secrets.yaml`.

## The secrets tool

```sh
nixlab secrets list              # every value: generated or from elsewhere, set or missing
nixlab secrets sync              # create what's missing
nixlab secrets sync --generated-only   # only what needs nobody (what CI runs)
nixlab secrets set cloudflare_token
nixlab secrets get pihole_password
```

- **`sync`** creates every Secret your config needs. Passwords and keys (Pi-hole's password, the WireGuard key pair, single sign-on's client secrets, ...) are generated. You're asked only for values that come from somewhere else, such as a Cloudflare token, S3 keys or a webhook URL. `nixlab start` runs it. Turning something on doesn't need it any more when every new value is generated: [the render workflow generates them](#generated-secrets-appear-by-themselves). Run it when you're asked for a value, or when the render says only your key can add one. It also offers to delete the files of features you turned off (`--yes` deletes without asking).
- **`sync --generated-only`** does only what needs nobody: generated values and fixed defaults, for Secret files that don't exist yet, encrypted for the recipients in `.sops.yaml`. It needs no private key and asks nothing, and lists what it left: values from elsewhere, and generated values only your key can add. The render workflow runs it.
- **`list`** shows one table: each value, where it comes from, whether it's set, and which Secrets carry it.
- **`set <value>`** sets one value, asking for it hidden (or reading stdin in a script). A value several Secrets carry, like `pihole_password` (Pi-hole and ExternalDNS), is updated in all of them. `set <value> --generate` makes a new random one. A `nixlab.database`'s password applies itself: the database sets it at its next start, which the new value causes ([nixlab.database](./app-modules.md#nixlabdatabase)). A password a database of your own keeps (a Secret key with a `database` hint) is different: a new one would lock its apps out, so `set` explains how to change it in the database (`ALTER USER ... PASSWORD`) and asks first; in a script it refuses unless you add `--force`.
- **`get <value>`** prints one value.
- **`edit <namespace>/<name>`** opens one Secret in your editor, through SOPS.

### The nodes' secrets

The same commands cover `secrets.yaml`. Which values the nodes need comes from your config: every `sops.secrets` entry a node declares for `secrets.yaml` (nixlab's, for the features you turned on, and your own in `extraNixosModules`), read from your nodes' configuration when the command runs, plus `disk_encryption_passphrase` while a node has `encrypt` (`nixlab install` and `unlock` read it).

```sh
nixlab secrets list                        # a second table: each node secret, set or MISSING, and the nodes that use it
nixlab secrets sync                        # also generates the missing ones that can be
nixlab secrets set tailscale_auth_key      # asks for it, hidden; or from stdin: ... | nixlab secrets set <name>
nixlab secrets set private_ssh_key < ~/.ssh/nixlab-cluster
nixlab secrets get disk_encryption_passphrase
```

- **Generated** when missing (`sync`, or `set <name> --generate`): `k3s_token`, `disk_encryption_passphrase`, `ups_password`, `nas_password_<user>` (random hex). The rest you set: `tailscale_auth_key`, `user_password` (what you type is stored as a sha-512 crypt hash), `private_ssh_key` (it must be the private half of `clusterSshKey`, or `set` refuses), and your own. `cluster_age_key` is `split-key`'s.
- **Replacing one something else remembers** asks first, and in a script refuses without `--force`: the k3s token (the cluster keeps the token it was created with: rotate it there too, `sudo k3s token rotate --new-token <new>` on a master) and the disk passphrase (each encrypted disk needs it added first, `cryptsetup luksAddKey`).
- **A change is committed and pushed** (just `secrets.yaml`; `--no-commit`: not), and the command says which nodes use it: they get it at their next upgrade, or now with `nixlab upgrade` (`--apply` runs it once the change is pushed).
- A name your config doesn't declare is refused: declare it first (below). `list` also names keys in `secrets.yaml` that nothing declares any more.

Values keep the names they had in `secrets.yaml` before (`pihole_password`, `cloudflare_token`, ...), so older guides still apply: `nixlab secrets set <name>` replaces `sops set secrets.yaml '["<name>"]'`, for the cluster's values and the nodes' alike.

If something is missing, the render tells you which file and key, and what it takes:

```
secrets/k8s/monitoring/alertmanager-notifications.yaml: missing key ntfy-url: your ntfy topic's URL, e.g. https://ntfy.sh/<topic>. Set it: nixlab secrets set monitoring_ntfy_url
secrets/k8s/monitoring/grafana-admin.yaml: missing (the Secret monitoring/grafana-admin); admin-password: generated on your next push to main (the render workflow), or now: nixlab secrets sync
```

## Generated Secrets appear by themselves

Turning on single sign-on, a database, a login, monitoring or a catalog app with a generated password needs nothing from you: push the change. Before rendering, the render workflow (`.github/workflows/k8s-render.yml` in your repo) runs `nixlab secrets sync --generated-only`, commits the files it made to `main` as `chore(secrets): generate <names> [skip ci]`, and renders that commit. Your repo's CI check does the same for its own run, without committing, so a pull request turning something on passes.

**What's generated:** every value that isn't from elsewhere: passwords and tokens (random bytes from `openssl rand`, as hex, the length each declaration gives), both halves of the WireGuard server's key pair (`wg genkey`, and its public key), single sign-on's client secrets, and fixed defaults such as the VPN endpoint `vpn.<domain>` with Cloudflare. The same code as `nixlab secrets sync` on your workstation.

**When, and where:** only into Secret files that don't exist yet. A new file is made whole and encrypted with the public age keys in `.sops.yaml` (yours and the cluster's): the workflow needs no private key and can't decrypt anything. Two things need a key that opens a file, so they stay with `nixlab secrets sync` on your workstation, and the render says so (`... which only your age key can add ...: run nixlab secrets sync`):

- a generated key missing from a file that exists (say you added a generated key to an app's existing Secret);
- a value that's already set in another Secret, wanted in a new one: it's copied, never generated anew, so both keep the same value.

Single sign-on is laid out so turning it on, or adding a client, only makes new files: each client's secret goes in the app's Secret `sso-<id>` and in Dex's own copy, `dex-client-<id>` in the VPN's namespace. (Labs from before keep Dex's copies where they are, in `wireguard-secrets`.)

**What you're asked for:** values from elsewhere (the table below) are never generated. The workflow lists the missing ones with their hints in the run's summary, and the render fails with each one's hint and the `nixlab secrets set` command until it's set.

**Security:** values exist only in the runner's memory: generated into shell variables, passed through pipes (never a command line), encrypted by `sops` straight into the file; the step doesn't trace (`set +x`), the tool never prints a value, and anything it writes is created with `umask 077`. The workflow needs `contents: write` (it already had it, to push the rendered branch). If `main` is protected, let `github-actions[bot]` push to it, or the step fails and says to run `nixlab secrets sync` and push. The commit is made with the workflow's token, which starts no other workflow; `[skip ci]` covers a token that would. If `main` moved on meanwhile, the run stops without rendering: the newer push's run generates them, so nothing is rendered with values `main` never gets. The nodes upgrade from `main`, so they pick the generated files up with the next commit.

## Values from elsewhere

Everything else is generated, so these are the only values you ever type:

| Value | When |
|---|---|
| `cloudflare_token` | with `cloudflare.enable` (`Zone:DNS:Edit` on your domain) |
| `wireguard_server_endpoint` | without Cloudflare: the public IP or DNS name VPN clients connect to (with Cloudflare it's `vpn.<domain>`) |
| `<user>_wg_public_key` | one per VPN user (`nixlab add-wg-user` stores it) |
| `auth_client_id`, `auth_client_secret` | apps with `auth = true`: the OAuth client at your login provider ([Adding Apps](./adding-charts.md#requiring-a-login)) |
| `backup_s3_access_key_id`, `backup_s3_secret_access_key` | an S3 backup target or off-site copy ([backups](./backups.md)); with `backups.appendOnly`, a key that can't delete |
| `backup_prune_s3_access_key_id`, `backup_prune_s3_secret_access_key` | `backups.appendOnly`: the key that prunes old backups, with delete rights. It goes in `secrets.yaml`, for the master only, never in `secrets/k8s/` ([Backups the cluster can't delete](./backups.md#append-only-keys)) |
| `monitoring_telegram_bot_token`, `monitoring_discord_webhook_url`, `monitoring_smtp_password`, `monitoring_ntfy_url`, `monitoring_webhook_url`, `monitoring_deadmans_switch_url` | each [notification channel](./monitoring.md#notifications) you turn on |
| your apps' own values | each key an app's `secrets` names, unless it says `generate` |

A few values are for the nodes only and must never reach the cluster: the prune key of `backups.appendOnly`, which can delete backups. `nixlab secrets` keeps those in **`secrets.yaml`** (top-level keys, like the k3s token), not in `secrets/k8s/`: `list` shows them as `(secrets.yaml: the nodes only)`, and `sync`, `set` and `get` work on them as on the rest. The master reads them with sops-nix.

## Your apps' Secrets

Declare a Secret next to the app that uses it. With `nixlab.webApp`:

```nix
# apps/myapp.nix
{ nixlab, ... }:

nixlab.webApp {
  name = "myapp";
  image = "ghcr.io/me/myapp:1.2.3";
  port = 8080;
  secrets.myapp-credentials = {
    db-password.generate = 32; # random, made by `sync`
    api-key = "myapp_api_key"; # from elsewhere: `sync` asks for it
  };
  secretEnv.API_KEY = {
    secret = "myapp-credentials";
    key = "api-key";
  };
}
```

Any app module can do the same with `nixlab.appSecrets.<name> = { namespace = "myapp"; keys = { ... }; };`. Then run `nixlab secrets sync`, commit and push. Removing the app removes its Secrets too (`sync` offers to delete the file).

`extraSecrets` in your `flake.nix` still works: each entry names a Secret key and its value (`{ namespace; secretName; secretKey; sopsSecretName = "myapp_api_key"; }`).

## Secrets for the nodes themselves

For something running on the nodes, declare the value with sops-nix in a module you pass as `extraNixosModules`, then store it with `nixlab secrets set myapp_api_key` (asked for, hidden; it's one of the nodes' secrets as soon as the module declares it):

```nix
# flake.nix
outputs =
  { nixlab, ... }:
  nixlab.lib.mkFlake {
    src = ./.;
    extraNixosModules = [ ./nodes.nix ];
  };
```

```nix
# nodes.nix
{ config, ... }:

{
  sops.secrets.myapp_api_key = { }; # /run/secrets/myapp_api_key, root-only
  services.myapp.apiKeyFile = config.sops.secrets.myapp_api_key.path;
}
```

Pass the *path* to services, never the value.

## How the cluster's Secrets reach it

1. **The render carries `secrets/k8s/` as it is, encrypted.** nixlab copies the files byte for byte (SOPS' integrity check covers their exact content). For a per-app backup it copies the shared credentials under each volume's name and adds the non-secret repository address. The `.sops.yaml` rule for `secrets/k8s/` allows that (`mac_only_encrypted`, and those keys in `unencrypted_regex`).
2. **The GitOps controller decrypts them in the cluster:**
   - **Argo CD**: its repo server builds the `nixlab-secrets` directory with Kustomize, and [KSOPS](https://github.com/viaduct-ai/kustomize-sops) decrypts the files;
   - **Flux**: the `nixlab-secrets` Kustomization decrypts them itself (SOPS is built into Flux);
   - **without GitOps**: the master decrypts and applies them (`nixlab-k8s-secrets`).
3. **The cluster's age key** reaches the cluster from the master: `nixlab-age-key` places it as the `sops-age` Secret where the controller reads it (`argocd`, or `flux-system`). Without GitOps, `nixlab-k8s-secrets` decrypts with it too.

Checked before anything is published: the render refuses a file that isn't encrypted, a missing file or key, or a file nixlab must add to that wasn't encrypted with the right rule. Decrypted values never go through git, CI or the render.

Your own Secrets go in a second app, `nixlab-secrets-apps`, which syncs with your apps: their namespaces may be ones your apps create.

Pods read their Secrets when they start, so a changed value would only reach them at their next restart. Every Deployment, StatefulSet and DaemonSet (nixlab's, charts', yours) whose pods use one of these Secrets (a volume, `env` or `envFrom`) carries a hash of its encrypted files in its pod template (`nixlab.dev/secrets-hash`): a changed file changes the hash, which rolls the pods. Re-encrypting a file (a new age key, `nixlab rekey`) rolls them too.

## The cluster's key

Whoever can read the Secret `sops-age` (anyone allowed to read Secrets in `argocd` or `flux-system`), or takes over Argo CD's repo server or Flux, has the key it holds. So that key is the cluster's own: `cluster_age_key` in `secrets.yaml`, decrypted on the master by sops-nix. It opens `secrets/k8s/` and nothing else. Your key (the nodes' one) opens both: the nodes are trusted with everything.

In `.sops.yaml`, the rule for `secrets/k8s/` lists both keys; the rule for `secrets.yaml` lists only yours. Never add the cluster's key there.

`nixlab start` sets this up (and `nixlab doctor --fix` in a repo that lacks it). **Labs from before** gave the cluster the nodes' key, so anyone with that key could also decrypt `secrets.yaml` from your repo: the disk passphrase, the k3s token, the cluster SSH key, every VPN user's private key. Their nodes say so when they're built (a warning about `split-key`). To fix it:

```sh
nix run .#secrets -- split-key   # or: nixlab secrets split-key
git add .sops.yaml secrets.yaml secrets/k8s && git commit -m "The cluster gets its own age key" && git push
```

`split-key` generates the key (`age-keygen`), stores it in `secrets.yaml` (`sops set`), adds its public key to the `secrets/k8s/` rule in `.sops.yaml`, and re-encrypts every file in `secrets/k8s/` for it (`sops updatekeys`), then checks that it opens them and doesn't open `secrets.yaml`. Running it again does nothing. If your `.sops.yaml` has a shape it doesn't know (no `key_groups` list, or another rule catching `secrets/k8s/` files first), it changes nothing and prints the steps to do by hand.

Once the master is deployed, Argo CD or Flux gets the new key. The re-encrypted files change their pods' `nixlab.dev/secrets-hash`, so those pods restart once: expected. Until then the cluster keeps decrypting with the old key, which still opens `secrets/k8s/`.

The old key was in the cluster, so treat what it opens as exposed if you have reason to think someone read it: [replace it](#replacing-the-age-key) with `nixlab rekey`, and rotate what `secrets.yaml` holds.

## The leak guard

`nixlab start` turns on a git hook (`.githooks/pre-commit`) that refuses a commit putting a secret in the repository in plain text:
- a private key, or your age key;
- an `.env` file;
- an unencrypted file in `secrets/k8s/`, or an unencrypted `secrets.yaml`;
- a Kubernetes Secret manifest in plain text anywhere else.

`nixlab doctor` runs the same check on every file already in the repository. If a secret was ever pushed, removing it isn't enough: rotate it (`nixlab secrets set`, or a new key), because git history and any clone still have it. To skip the hook once when you're sure: `git commit --no-verify`.

## Replacing the age key

```sh
nixlab rekey          # a new key joins the old one everywhere; secrets.yaml and secrets/k8s/ are encrypted for it, committed and pushed
nixlab rekey --finish # once pushed: the old key goes everywhere
```

The first step adds the new key on your workstation and on every node (and, in labs from before [the cluster's key](#the-clusters-key), in the cluster's copy), then re-encrypts every secret for the new key only. The cluster's key stays as it is. Nothing is ever left unable to decrypt.

## Don't lose your key

Lose your age key (`~/.config/sops/age/keys.txt`, or wherever `SOPS_AGE_KEY_FILE` points) without a copy anywhere else, and `secrets.yaml` can't be decrypted again: not the k3s token, not the disk passphrase, not a VPN user's private key, and not `backup_restic_password` -- so your [backups](./backups.md) are gone too, since restic needs that password to open its own repository. `secrets/k8s/` still opens with [the cluster's key](#the-clusters-key), but that key never opens `secrets.yaml`. There's no way around losing it other than not losing it: have at least one of these before you need it.

**A node is not a backup.** Every node already carries a copy of your age key (`/persist/etc/sops-nix/keys.txt`, put there by `install` and kept in step by `rekey`): that's how [sops-nix](https://github.com/Mic92/sops-nix) decrypts `secrets.yaml` and `secrets/k8s/` on it, with the same key as your workstation, not a key of its own. Losing every node loses every one of those copies at once; a second recipient (below) is a genuinely different key, kept somewhere a lost or stolen machine can't reach.

### A second recipient

```sh
nixlab secrets add-recipient <age public key or age-plugin-yubikey recipient>
nixlab secrets remove-recipient <age public key>
```

Adds (or removes) a key everywhere yours already is: every rule in `.sops.yaml`, rekeyed into `secrets.yaml` and every file in `secrets/k8s/` (the same `sops updatekeys` [`rekey`](#replacing-the-age-key) uses). Afterwards *either* key decrypts everything; this never touches a node or [the cluster's key](#the-clusters-key) (`split-key`'s) -- it only gives you, the person, a second way in. Keep the new identity file somewhere your workstation isn't: another computer, a password manager, a safe.

**A YubiKey (or another `age-plugin-*` identity)** works as a recipient too: generate it with [age-plugin-yubikey](https://github.com/str4d/age-plugin-yubikey) (`age-plugin-yubikey --generate`, which prints an `age1yubikey1...` recipient), then `nixlab secrets add-recipient age1yubikey1...`. What matters is *where decryption happens*, not where the recipient was generated: whoever runs `sops -d` (or `nixlab secrets`) with that identity needs `age-plugin-yubikey` on their `PATH` and the key plugged in, right there, at that moment -- your workstation, if that's where you'd recover from; nowhere else needs it, since the nodes and the cluster go on using the keys they already have.

Compromised, or the hardware's gone: `nixlab secrets remove-recipient <its public key>` takes it back out and rekeys everything so it no longer decrypts anything. It refuses to remove the key you're currently running it with, the cluster's own key, or the last recipient left on any file.

### A paper backup

```sh
nixlab secrets backup-key
```

Prints the age key as text and as a QR code, to your terminal only -- never to a file, never to a log (it refuses outright when stdout isn't a terminal, short of `--force-stdout`, which only exists for scripts that truly mean it and know what that means). Write it down or scan it, store it offline and away from this machine -- a safe, a document at a bank, a password manager on another device -- never a photo that syncs to the cloud. It then asks you to confirm you stored it, and records only that you did, as a timestamp next to the key file (`<keyfile>.backup-confirmed`): never the key itself.

`nixlab start` offers this right after it makes a new age key, in a terminal; run it again any time, for a fresh copy or a second person's backup. `nixlab doctor` warns when `.sops.yaml` has only one recipient and no confirmed backup either -- losing the key would then be unrecoverable -- and names the fix: a second recipient, or this.

### Shamir's Secret Sharing

For splitting the key itself (rather than holding a second whole one), age doesn't build this in, but [ssss](http://point-at-infinity.org/ssss/) (Shamir's Secret Sharing Scheme, packaged as `ssss` in nixpkgs) can split any short secret into *N* shares where any *K* of them reconstruct it. Give it just the `AGE-SECRET-KEY-1...` line, not the whole file with its comments:

```sh
grep AGE-SECRET-KEY ~/.config/sops/age/keys.txt | ssss-split -t 3 -n 5   # any 3 of these 5 shares rebuild it
ssss-combine -t 3                                                        # paste 3 shares back in to get it back
```

Give each share to a different trusted person or put it in a different place (a safe, a lawyer, a relative); none of them alone can decrypt anything, but any three together can. nixlab doesn't automate this (reconstructing is a manual, deliberate act, which is the point), but a second recipient and a Shamir split aren't exclusive: use `add-recipient` for day-to-day recovery and keep a Shamir-split paper backup of either key for the worst case.
