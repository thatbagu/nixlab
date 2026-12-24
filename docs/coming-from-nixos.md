# Coming From Your Own Flake

This page is for you if you already run NixOS with a flake of your own: your own modules, agenix or sops, a reverse proxy you configured. It says what nixlab takes over, what stays yours, and how the two fit together.

## Your lab is a flake that uses nixlab

nixlab is a [flake](./glossary.md#flake) you *use*, not a repository you copy. Your lab's repository is small and holds only your configuration. Its `flake.nix` is a few lines:

```nix
{
  inputs.nixlab.url = "github:thatbagu/nixlab/v0.38.2";
  outputs = { nixlab, ... }: nixlab.lib.mkFlake { src = ./.; };
}
```

Upgrading nixlab means changing that one release in `inputs.nixlab.url` (Renovate opens the pull request for you). `nixlab start` creates the repository from a template once; after that, nothing of nixlab's is copied into it.

## What nixlab takes over

On every machine, nixlab owns the operating system's base and the platform on top of it:

- **The system itself:** boot, the disk layout, the clean root on every boot (only `/persist` is kept), networking, the firewall, users and SSH.
- **How apps are reached:** the gateway (Traefik or Cilium's on Kubernetes, Caddy without it), certificates, DNS, single sign-on and the VPN.
- **Running and keeping apps:** Kubernetes (k3s) and its GitOps controller when you use it, backups, monitoring, updates.

So you don't run your own reverse proxy or certificate setup next to it: both would compete for ports 80 and 443. Instead, give your own services to nixlab as apps, and they get the gateway, certificates and backups like everything else.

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

nixlab uses sops (through sops-nix), which also encrypts to age keys. Your existing age key works as is. `nixlab secrets list` shows every value your lab needs; set each one with `nixlab secrets set <name>` (it asks for the value), and nixlab encrypts it for your machines.
