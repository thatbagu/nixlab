# Write your own app

For anything not in the [App Catalog](https://nixlab.sh/docs/catalog.md).
Your own apps live in `apps/`, one file each: `apps/<name>.nix`, or
`apps/<name>/default.nix` for bigger ones. nixlab picks up every file
there automatically; a file starting with `_` is skipped.

## Which helper

| Helper | Use it for | Runs |
|---|---|---|
| `nixlab.webApp` | one container image, always on Kubernetes | Kubernetes only |
| `nixlab.app` | the same app, but it also needs to run **natively** on a node (no Kubernetes, or a `runtime` you'll switch later) | Kubernetes, or Podman/a NixOS module on a node |
| `nixlab.composeApp` | you already have a `docker-compose.yml` with several services | Kubernetes (one pod), or Podman on a node |
| `nixlab.chartApp` | the app ships as a Helm chart | Kubernetes |
| `nixlab.database` | a plain PostgreSQL for one app of your own | Kubernetes |

When none of these fit, write the [nixidy](https://nixidy.dev) module
yourself: see
[Apps in Depth: Writing the module yourself](https://nixlab.sh/docs/app-modules.md#writing-the-module-yourself).

Full option reference for every helper:
[Apps in Depth](https://nixlab.sh/docs/app-modules.md). The everyday
options (most tasks only need these):
[Adding Apps](https://nixlab.sh/docs/adding-charts.md).

## The quick way (one container image)

```bash
nixlab new-app uptime-kuma docker.io/louislam/uptime-kuma:1.23.16 3001
```

writes `apps/uptime-kuma.nix` with the image pinned by digest
(`nixlab.webApp`), and asks before committing and pushing it (`--no-commit`
to do that yourself).

## A Helm chart

Pin it first, in `pins/default.nix` (named `"<repo>/<chart>"`):

```nix
# pins/default.nix
{
  charts."someorg/myapp" = {
    repo = "https://charts.someorg.example/";
    version = "1.4.2";
  };
}
```

Then, in `apps/myapp.nix`:

```nix
# apps/myapp.nix
{ nixlab, charts, ... }:

nixlab.chartApp {
  name = "myapp";
  chart = charts.someorg.myapp;
  host = "myapp.${nixlab.vars.domain}";
  service = "myapp"; # the chart's Service, and its port
  port = 8080;
  backupClaims = [ "data-myapp-0" ];
}
```

## A Compose file

```nix
# apps/myapp.nix
{ nixlab, ... }:

nixlab.composeApp {
  name = "myapp";
  file = ./myapp/docker-compose.yml;
}
```

What carries over and what doesn't (bind mounts, `privileged`, `secrets:`,
...): [Apps in Depth: nixlab.composeApp](https://nixlab.sh/docs/app-modules.md#nixlabcomposeapp).

## Running it natively too

Use `nixlab.app` instead of `nixlab.webApp`, with `runtime = "native"` and
`node = "<hostname>"` (or leave `runtime` unset: it follows
`kubernetes.enable`). See
[Apps in Depth: nixlab.app](https://nixlab.sh/docs/app-modules.md#nixlabapp)
for what a native app gives up (no `sidecars`, `vpnEgress`, several
`replicas`, ...) and what `volumes` (not `storage`) look like there.

## Checking it

1. `nixlab render` (output in `./result/<app>/`), and/or `nix flake check`.
2. Commit, then push.
3. After CI passes: `nixlab status` (or `--offline`).

## Never without asking first

These change or destroy real machines or data. Explain what will happen and
wait for explicit confirmation before running any of them:

- **Commands that wipe a disk or a machine:** `nixlab install`,
  `nixlab add-node`, `nixlab replace-node`, `nixlab remove-node`,
  `nixlab reinstall`.
- **Commands that delete or replace data/volumes:** `nixlab restore`,
  `nixlab import data` (especially with `--apply`).
- **Setting `fresh = true`** on an app (`apps.<name>.fresh`): its data is
  *not* carried over on its next runtime switch.
- **`nixlab rekey`**: replaces the age key that decrypts `secrets.yaml`.
- **Printing or committing secret values**: never run `nixlab secrets get`
  and paste the output anywhere, and never put a decrypted secret in a
  commit, a comment, or your own output.
- **Any `--force` flag** (e.g. `nixlab secrets set --force`,
  `nixlab import data --force`, `nixlab upgrade --force`): it skips a
  safety check on purpose.

Safe to run freely: `nixlab render`, `nix flake check`, `nixlab status`,
`nixlab doctor` (without `--fix`), `nixlab logs`.
