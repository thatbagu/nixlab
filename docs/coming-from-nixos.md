# Coming From Your Own Flake

*For existing NixOS users. Starting fresh? Skip this page and go to [Getting Started](./getting-started.md).*

This page is for you if you already run NixOS with a flake of your own: your own modules, agenix or sops, a reverse proxy you configured. It says what nixlab takes over, what stays yours, and how the two fit together.

## Your lab is a flake that uses nixlab

nixlab is a [flake](./glossary.md#flake) you *use*, not a repository you copy. Your lab's repository is small and holds only your configuration. Its `flake.nix` is a few lines:

```nix
{
  inputs.nixlab.url = "github:nixlab-sh/nixlab/v0.41.0";
  outputs = { nixlab, ... }: nixlab.lib.mkFlake { src = ./.; };
}
```

Upgrading nixlab means changing that one release in `inputs.nixlab.url` (Renovate opens the pull request for you). `nixlab start` creates the repository from a template once; after that, nothing of nixlab's is copied into it.

## What nixlab takes over

On every machine, nixlab owns the operating system's base and the platform on top of it:

- **The system itself:** boot, the disk layout, the clean root on every boot (only `/persist` is kept), networking, the firewall, users and SSH.
- **How apps are reached:** the gateway (Traefik or Cilium's on Kubernetes, Caddy without it), certificates, DNS, single sign-on and the VPN.
- **Running and keeping apps:** Kubernetes (k3s) and its GitOps controller when you use it, backups, monitoring, updates.

## Your reverse proxy

nixlab's gateway serves every app on ports 80 and 443, so a second reverse proxy of your own can't run next to it. What you can do instead:

- **Without Kubernetes, nixlab's gateway is Caddy.** Add your own sites to it from a module in `extraNixosModules`; they merge with nixlab's (below: ten or more at once).
- **On Kubernetes, the gateway is Traefik** (or Cilium's). Tune Traefik through `overrides.traefik.values` in `vars.nix`.
- **Better, for services you'd like nixlab to manage:** turn them into apps ([Apps in Depth](./app-modules.md)). They then get the gateway, certificates, single sign-on and backups like everything else.

Replacing nixlab's gateway with your own isn't supported: app routing, certificates and the login all depend on it. See [Customizing nixlab](./customizing.md) for every way to change things without forking.

### Ten or more vhosts at once

Without Kubernetes, adding many existing sites to Caddy is no harder than one:

```nix
# ./modules/my-sites.nix
{ lib, ... }:
let
  sites = {
    "grafana.old.example.com" = 3000;
    "paperless.old.example.com" = 8000;
    "jellyfin.old.example.com" = 8096;
    # ...
  };
in
{
  services.caddy.virtualHosts = lib.mapAttrs (_: port: {
    extraConfig = "reverse_proxy 127.0.0.1:${toString port}";
  }) sites;
}
```

A whole existing Caddyfile can go in as is with `services.caddy.extraConfig = builtins.readFile ./Caddyfile;`, as long as its sites don't clash with nixlab's. Change one of nixlab's own settings with `lib.mkForce`.

## What stays yours

| In your repo | What it is |
|---|---|
| `vars.nix` | Your settings: machines, domain, apps, choices. Typed, so mistakes fail before anything deploys. |
| `apps/` | Your own apps, beyond the catalog. See [Apps in Depth](./app-modules.md). |
| `catalog/` | Catalog entries of your own, or your versions of nixlab's. See [Writing a Catalog Entry](./catalog-entries.md). |
| `hosts/<name>/hardware-configuration.nix` | Each machine's hardware, read at install. |
| `secrets.yaml`, `secrets/k8s/` | Your secrets, encrypted with [sops](https://github.com/getsops/sops) and your [age key](./glossary.md#age-key). See [Secrets](./secrets.md). |
| `pins/` | Images, charts and releases you pin yourself. |

## Bringing your own NixOS modules

`mkFlake` takes your own modules next to nixlab's:

```nix
outputs = { nixlab, ... }: nixlab.lib.mkFlake {
  src = ./.;
  extraNixosModules = [ ./modules/my-tweaks.nix ];  # added to every machine
};
```

`extraAppModules` does the same for Kubernetes apps, and `extraVarsModules` adds settings of your own to `vars.nix`. Anything your modules write outside `/persist` is gone at the next boot; to keep a folder, list it in `environment.persistence."/persist".directories`.

## Secrets: coming from agenix

nixlab uses sops (through sops-nix) with [age](https://age-encryption.org) keys. There's no automatic converter from agenix; moving over is a one-time manual step:

1. **Your key.** If your agenix secrets are encrypted to an age key, you can reuse that key file as nixlab's (`~/.config/sops/age/keys.txt`). If they're encrypted to SSH keys, keep using those to decrypt them below, and let `nixlab init` create a new age key for nixlab (convert an SSH key with [ssh-to-age](https://github.com/Mic92/ssh-to-age) only if you want one key for both).
2. **Decrypt each secret** the way you do today: `agenix -d secret.age`, or `age -d -i <your key> secret.age`.
3. **Set it in nixlab:** `nixlab secrets list` shows every value your lab needs; `nixlab secrets set <name>` asks for each one and encrypts it for your machines. A secret of your own (for your own modules) goes into `secrets.yaml` the same way.

Delete the decrypted copies afterwards.
