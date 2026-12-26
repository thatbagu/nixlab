# Passwords and Keys

nixlab generates almost every password your [lab](./glossary.md#lab) needs and keeps them encrypted in your repo. This page is what you need day to day; how it works underneath is in [Managing Secrets](./secrets.md).

## Your key

`nixlab start` creates one key that unlocks everything: your **age key**, in `~/.config/sops/age/keys.txt` on your laptop. Every password in your repo is encrypted for it, so the repo is safe to push (even to a public GitHub repo).

**Back this key up offline** (a password manager, a USB stick in a drawer). Without it, nobody can decrypt your secrets or the backups that depend on them, you included. `nixlab start` offers to print it and a QR code for exactly that, right after making it; any time after, `nixlab secrets backup-key`. A second way in (another key, or a YubiKey) works too: see [Don't lose your key](./secrets.md#dont-lose-your-key).

`nixlab start` also creates `~/.ssh/nixlab-cluster`, the SSH key for logging in to your machines.

## Seeing and changing passwords

```bash
nixlab secrets list                          # every value, the machines' too: where it comes from, whether it's set
nixlab secrets get pihole_password           # print one
nixlab secrets set cloudflare_token          # change one (asks for it, hidden)
nixlab secrets set pihole_password --generate   # a new random one
nixlab secrets set user_password             # your password on the machines (stored hashed)
```

Commit and push after a change to the cluster's (`secrets/`); a change to the machines' own (`secrets.yaml`) is committed and pushed for you (`--no-commit`: not). The lab picks it up.

## When you turn something on

Passwords and keys nixlab can generate appear by themselves: push the change, and the [render](./glossary.md#render) workflow generates them, encrypted, and commits them ([how](./secrets.md#generated-secrets-appear-by-themselves)).

Some features need a value from somewhere else: monitoring alerts (a Telegram bot token, a webhook), backups to S3 (access keys), a login [provider](./glossary.md#provider)'s OAuth client. After turning one on in `vars.nix`:

```bash
nixlab secrets sync     # generates what it can, asks for the rest
git add secrets/ && git commit -m "secrets for monitoring" && git push
```

If you forget, CI tells you which value is missing and the command that sets it.

The only values you ever type are ones from somewhere else:

| Value | When |
|---|---|
| `cloudflare_token` | with Cloudflare |
| `wireguard_server_endpoint` | without Cloudflare: your public IP or a dynamic DNS name |
| `backup_s3_access_key_id`, `backup_s3_secret_access_key` | backups to S3 |
| `auth_client_id`, `auth_client_secret` | [apps](./glossary.md#app) with `auth = true` (a login in front of them) |
| `monitoring_*` | each alert channel you turn on |

Turned on something for the machines themselves, like disk encryption, a UPS or NAS users? `nixlab secrets sync` generates their passwords too (so does `nixlab doctor --fix`), and `nixlab secrets set` stores the ones from elsewhere (a Tailscale key). The machines' secrets (in `secrets.yaml`) are committed and pushed for you; the machines get them at their next upgrade (`nixlab upgrade`: now).

## Your app's secrets

An app can ask for its own:

```nix
# apps/myapp.nix
{ nixlab, ... }:

nixlab.webApp {
  name = "myapp";
  # ...
  secrets.myapp-credentials = {
    password.generate = 32; # random
    api-key = "myapp_api_key"; # you're asked for it
  };
  secretEnv.API_KEY = {
    secret = "myapp-credentials";
    key = "api-key";
  };
}
```

Then `nixlab secrets sync`, commit, push. See [Adding Apps](./adding-charts.md#secrets).

## Keeping secrets out of git

`nixlab start` turns on a check that refuses a commit with a private key, your age key, an `.env` file, or a secrets file or Kubernetes Secret in plain text. If a secret was ever pushed unencrypted, deleting it isn't enough: change it (`nixlab secrets set`), since git history still has the old one.

If your age key leaks, or you want a new one: `nixlab rekey` (it commits and pushes the re-encrypted secrets), then `nixlab rekey --finish`.
