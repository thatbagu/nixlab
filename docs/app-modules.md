# Apps in Depth

[Adding Apps](./adding-charts.md) covers the everyday way to add an app. This page is the full reference: every option of nixlab's app helpers, what they render, and how to write an app module by hand when no helper fits.

An app file in `apps/` is a [nixidy](https://nixidy.dev) module. It receives:

- `nixlab`: the helpers below, and `nixlab.vars` (your settings, as the platform's modules see them; see [the table](#the-vars-available-to-modules))
- `vars`: the same settings
- `charts`: the Helm charts pinned in nixlab and in your `pins/default.nix`, as `charts.<repo>.<chart>`
- `lib`: nixpkgs' lib

A helper returns a module, so an app file can be just the helper call, or several merged with `lib.mkMerge [ ... ]`. The helpers live in nixlab's `lib/apps/`, one file each (`web-app.nix`, `app.nix`, ...): read them to see exactly what each one renders. `nixlab render` puts the result in `./result/<app>/`.

## The helpers at a glance

| Helper | For | Runs |
|---|---|---|
| `nixlab.webApp` | one container image, with a route, volumes, Secrets | Kubernetes |
| `nixlab.app` | the same app, described once, on Kubernetes or natively on a node | Kubernetes, or Podman / a NixOS module on a node |
| `nixlab.composeApp` | a `docker-compose.yml`, as one app | Kubernetes (one pod), or Podman on a node |
| `nixlab.chartApp` | a Helm chart, with nixlab's route and backups | Kubernetes |
| `nixlab.database` | a PostgreSQL for one app, with a generated password | Kubernetes |
| `nixlab.appSecrets` | a Secret, in a hand-written module (an option you set, not a function) | either |
| `nixlab.preferWorkers` | the worker-preferring affinity `webApp` uses, for your own Deployments | Kubernetes |

The [App Catalog](./catalog.md) is built on these helpers: each catalog app you turn on becomes a call to `nixlab.app` (natively, or as its NixOS image on Kubernetes, if allowed), `nixlab.webApp` (an entry with its own image) or `nixlab.chartApp` (an entry with its upstream Helm chart). See [Writing a catalog entry](./catalog-entries.md); your own entries go in your repo's `catalog/`.

## `nixlab.webApp`

What it renders:
- a **Deployment** running the image, with a readiness check on the port and no privilege escalation;
- a **Service**, and an **HTTPRoute** at `https://<host>` through the gateway, which gets an HTTPS listener and a cert-manager certificate for that host;
- a **DNS name** in Pi-hole, registered by ExternalDNS;
- a **PersistentVolumeClaim** for every `storage` entry (Longhorn, or local-path on one machine), never pruned by the GitOps controller and covered by backups;
- its **Secrets** (`secrets`), its **status page monitor**, and with `auth` the login in front of it;
- who reaches it, `exposure`: your LAN and the VPN by default (an allow-list on the route), or anyone, only VPN users, or nobody (see [Who can reach an app](./adding-charts.md#who-can-reach-an-app-exposure)).

| Option | Default | |
|---|---|---|
| `name` | (required) | app, namespace and hostname prefix: lowercase, digits, dashes |
| `image` | (required) | pin a version or digest, never `:latest` (`new-app` pins the digest) |
| `port` | (required) | the port the container listens on |
| `host` | `"<name>.<domain>"` | `null`: no route (reachable only inside the cluster) |
| `namespace` | `name` | |
| `storage` | `{ }` | volumes: `{ "/data" = "1Gi"; }` |
| `claims` | `{ }` | more volumes, backed up but not mounted in the app's container (for sidecars): `{ db = "5Gi"; }` is claim `<name>-db` |
| `mounts` | `{ }` | claims to mount in the app's container: `{ "/var/lib/db" = "db"; }` |
| `env` | `{ }` | `{ TZ = "UTC"; }` |
| `secretEnv` | `{ }` | `{ API_KEY = { secret = "myapp"; key = "api-key"; }; }` |
| `secrets` | `{ }` | Secrets in its namespace: `{ myapp = { password = { generate = 32; }; api-key = "myapp_api_key"; }; }` (made by `nixlab secrets sync`) |
| `command`, `args` | the image's | |
| `replicas` | `1` | apps with `storage` are replaced, not rolled, on update |
| `resources` | 50m CPU / 64Mi requested, 512Mi limit | |
| `runAsUser` | `null` | a UID, if the image can run as non-root |
| `serviceAccountToken` | `false` | mount the pod's Kubernetes API token: only for an app that talks to the Kubernetes API (the namespace's `default` ServiceAccount: give it a Role in `extraResources`) |
| `responseHeaders` | `{ }` | set on every response: `{ "Cache-Control" = "no-store"; }` |
| `routeRules` | `null` | the HTTPRoute's rules in full (Gateway API); each rule gets the app as its backend unless it names one |
| `healthcheck` | `"/"` | the path the status page checks |
| `auth` | `false` | a login in front of the app (`auth` in `vars.nix`; see [Adding Apps](./adding-charts.md#requiring-a-login)) |
| `exposure` | `"lan"` (`"public"` under `edge.domains`) | who reaches it: `"lan"` (your LAN and the VPN), `"public"`, `"vpn"` (only VPN users, through the VPN) or `"none"` (no route); see [Who can reach an app](./adding-charts.md#who-can-reach-an-app-exposure) |
| `vpnGroups` | every VPN user | with `exposure = "vpn"`: only these VPN groups' users (`[ "family" ]`), 403 for the rest |
| `allowFrom` | `[ ]` | apps (their namespace) or namespaces whose pods may connect to the app; apps are isolated from each other otherwise, see [Isolation](./adding-charts.md#apps-are-isolated-from-each-other) |
| `calls` | `[ ]` | apps this app connects to: each lets it in (the dependency written once, on the caller) |
| `isolation` | `true` | `false`: every pod in the cluster may connect to the app's namespace |
| `devices` | `[ ]` | host devices, e.g. `[ "/dev/serial/by-id/..." ]`: the container runs **privileged** on `node` |
| `node` | `null` | pin the pod to this node (hostname); needed with `devices` |
| `vpnEgress` | `null` | `{ provider; env ? { }; secretEnv ? { }; }`: outgoing traffic through a VPN provider (gluetun, with a kill switch) |
| `sidecars` | `[ ]` | more containers in the pod (Kubernetes container attrsets); they mount volumes by claim name, `<name>-<path with / as ->` |
| `extraVolumes`, `extraMounts` | `[ ]` | more pod volumes (e.g. a ConfigMap) and the container's mounts of them |
| `initContainers` | `[ ]` | containers that run to completion before the app's (Kubernetes container attrsets) |
| `container` | `{ }` | more fields for the app's container (e.g. `workingDir`, `securityContext.capabilities`), merged over nixlab's |
| `hostAliases` | `[ ]` | the pod's `/etc/hosts` entries (`{ ip; hostnames; }`) |
| `preferWorkers` | `true` | schedule on workers when there are any (the master keeps running pods if no worker can) |
| `syncWave` | `4` | see [Sync waves](#sync-waves) |
| `extraResources` | `[ ]` | more Kubernetes objects for the app, as attrsets |

**Its selector stays the same:** the Deployment's and Service's selector is `app.kubernetes.io/name: <name>`, nothing else (`labels` go on the Deployment and its pods, not in it), in every nixlab release. Kubernetes can't change a Deployment's selector, so an app keeps updating in place across upgrades; a test holds nixlab to it (`web-app-selector`). Moving an app, at the same name, to something with another selector (a Helm chart's) replaces its Deployment: the masters delete the old one once, for the GitOps controller to create the new one ([When an update breaks something](./updates-basics.md#when-an-update-breaks-something)).

## `nixlab.app`

One description, two places to run (`runtime`). On Kubernetes it is `webApp` (`volumes` becomes `webApp`'s own `volumes`, and every `webApp` option above applies). Natively, it becomes a systemd service on `node`: the image under Podman, or a NixOS module (`nixos`), with Caddy (no Kubernetes) or the Kubernetes gateway (at the node's `address`) in front.

| Option | Default | |
|---|---|---|
| `name`, `port`, `host`, `namespace`, `env`, `secretEnv`, `secrets`, `healthcheck`, `syncWave`, `exposure`, `allowFrom`, `calls`, `isolation` | | as `webApp` (`allowFrom`, `calls` and `isolation` apply on Kubernetes only: natively, only the gateway reaches the app's port anyway) |
| `runtime` | `"kubernetes"` | or `"native"` |
| `image` | `null` | required on Kubernetes; natively, the image or `nixos` |
| `nixos` | `null` | native only: a NixOS module that runs the app instead of an image, e.g. `{ services.uptime-kuma.enable = true; }` |
| `volumes` | `{ }` | its data, one volume each: `volumes.<name> = { size; native; kubernetes ? native; backup ? true; }`, e.g. `volumes.config = { size = "5Gi"; native = "/config"; }`. Natively, `native` is kept across reboots in `/persist` and backed up with restic (the app stops for the backup's minutes, so its files are copied at rest; not with `stateOn = "nas"`, whose data the NAS's snapshots keep); `size` applies on Kubernetes |
| `handover` | `{ }` | what its volumes need that the defaults don't give: `claims.<name>`, `volumes.<name>.subPath`/`owner`/`exclude`, `convert`, `hooks` (your own steps at five points of a runtime switch: `retire.running`, `retire.before`/`after`, `takeover.before`/`after`), `move = { enable = false; reason; }` or per switch (`move."native->image"`), as a catalog entry's `catalog/handover/<name>.nix`: [Hooks and conversions](./catalog-entries.md#hooks-and-conversions) |
| `node` | `null` | native: the node it runs on (required) |
| `stateOn` | `"node"` | native: `"nas"` keeps its volumes on the [NAS](./nas.md) (a dataset per app, mounted over NFS); on Kubernetes it says where its native data is, for a runtime switch |
| `devices` | `[ ]` | host devices; natively Podman passes just the device, unprivileged |
| `keepOldData` | `true` | when `runtime` changes, keep the data on the side it left (below); `false`: deleted there once handed over |
| `fresh` | `false` | when `runtime` changes, don't hand its data over: each side starts with what it has |

### Switching an app between Kubernetes and native

Switching `runtime` takes the data along, with per-app backups to S3 on and a `node` (where its native side is, also while it runs on Kubernetes): the side it leaves takes a final snapshot of each volume and hands it over, the side it reaches restores it before the app starts, only into empty paths (data of its own there is a conflict: the app doesn't start, nothing is overwritten). Both runtimes use the same backup repositories, so its regular backups follow it too. With `stateOn = "nas"`, keep the setting while it runs on Kubernetes: the NAS node hands its data over from its pool. The whole story, conflicts included: [Switching an app between Kubernetes and native](./catalog-entries.md#switching-an-app-between-kubernetes-and-native).

Natively, the app's port stays closed to the LAN: only the gateway reaches it. With monitoring on, `NixlabNativeAppDown` fires when a native app stops. Of the other `webApp` options, natively:

| Option | Natively |
|---|---|
| `env`, `secretEnv` | the container's environment; with `nixos`, the environment of the app's systemd service (the one named like the app, else the one with its volumes; refused if there's neither) |
| `command`, `args` | the container's entrypoint and arguments (image apps) |
| `resources` | Podman limits: `limits.memory` is `--memory`, `requests.memory` `--memory-reservation`, `limits.cpu` `--cpus` (`requests.cpu` only schedules pods: it has no native meaning) |
| `runAsUser` | `--user=<uid>:<uid>`, and its volumes' directories are that user's |
| `hostAliases` | `--add-host` entries |
| `responseHeaders` | set by the gateway, Kubernetes' or Caddy |
| `auth` | works natively too: Caddy's own `forward_auth`, to the native oauth2-proxy (`auth.provider`) or, with `sso.provider = "authelia"`, Authelia's forward-auth endpoint directly. Not yet together with `routeRules` (below). |
| `routeRules` | on Kubernetes as they are; natively served by Caddy: path matches `Exact` and `PathPrefix`, `method`, `headers` and `queryParams` `Exact`, the filters `RequestHeaderModifier`, `ResponseHeaderModifier`, `RequestRedirect` and `URLRewrite`, several backends by weight (each a native app, at port 80). Anything Caddy can't do exactly as Gateway API says (regular expressions, `RequestMirror`, `CORS`, other `ExtensionRef`s, `timeouts`, a backend's own `filters`, a backend that isn't a native app) is refused, naming the app and the rule; so is `routeRules` with `auth` |
| `replicas = 1`, `serviceAccountToken = false`, `preferWorkers` | accepted (one copy, on `node`, no Kubernetes API) |
| `vpnEgress`, `sidecars`, `extraResources`, `extraVolumes`, `extraMounts`, `initContainers`, `claims`, `mounts`, `container`, other `replicas`, `serviceAccountToken = true` | refused, with what to do instead (`vpnEgress` especially: natively the traffic would go out directly, with no kill switch) |

With `nixos`, the container options (`command`, `args`, `devices`, `resources`, `runAsUser`, `hostAliases`) are refused: set their equivalent in the module (e.g. `systemd.services.<name>.serviceConfig.MemoryMax`). A misspelt option is refused natively too, as on Kubernetes.

## `nixlab.composeApp`

| Option | Default | |
|---|---|---|
| `name`, `file` | (required) | the app's name, and the Compose file (`./paperless/docker-compose.yml`) |
| `service` | the only service with `ports` | the service the route goes to |
| `port` | its first `ports` entry | Kubernetes: the container side; natively: the node side (`"8080:80"` is 8080) |
| `host`, `namespace` | as `webApp` | |
| `volumeSizes` | 1Gi each | per named volume: `{ data = "10Gi"; }` |
| `runtime` | `"kubernetes"` | or `"native"`, with `node` (and optionally `stateOn = "nas"`) |
| anything else | | passed to `webApp` (e.g. `secretEnv`, `auth`); natively, as `nixlab.app`'s (above) |

How a Compose file maps:
- **On Kubernetes**, every service is a container in **one pod**. Their Compose names point at `127.0.0.1`, so they reach each other as in Compose, and two can't listen on the same port (a name Kubernetes can't take as a host name, like `db_backup`, isn't added: a warning says so). Named volumes become volumes (`<name>-<volume>`), backed up; a name that isn't a valid Kubernetes name (`postgres_data`) is made into one, with a short hash (`shop-postgres-data-7be89fcf`), and a valid one is kept as it is.
- **Natively**, the services run under Podman in one network, restart together, and named volumes are directories in `/var/lib/nixlab/<name>/<volume>`.
- `environment`, `command`, `entrypoint`, `user` (numeric), `working_dir`, `cap_add`/`cap_drop`, `extra_hosts` (for the whole pod), `tmpfs` (in memory), `devices` (the routed service's) and read-only volumes (`data:/srv:ro`, `read_only: true`) carry over, on both runtimes. On Kubernetes, a `user` with volumes makes its group (or its uid) the pod's `fsGroup`, so a new volume is writable for it (set `pod.securityContext.fsGroup` to override).
- **Variables are interpolated** as in Compose: `$$` is a `$`, `${VAR}`/`$VAR` its value, `${VAR:-default}`, `${VAR-default}`, `${VAR:?message}`, `${VAR:+other}`. Their values come from the app's `env`, then a `.env` file next to the Compose file (there's no shell environment at build time); a variable with no value and no default is refused. An `environment` entry without a value (`- FOO`, `FOO:`) takes its value from the same place, or is left unset.
- Ignored: `depends_on`, `healthcheck`, `restart` (Kubernetes and systemd restart services anyway), `container_name`, `labels`, `logging`, `expose`, `links` and `networks` (the services share one network), and `build` when there's an `image`.
- Any other key (`privileged`, `network_mode`, `pid`, `ipc`, `secrets`, `configs`, `security_opt`, `sysctls`, ...) is refused, as are bind mounts, `build` without an image and `env_file`, each with a message saying what to do instead.

## `nixlab.chartApp`

For an app that comes as a Helm chart, `nixlab.chartApp` gives it the same wiring as `webApp`: a route at its host (with a certificate), and per-app backups of the volumes you name. Pin the chart in `pins/default.nix` first (see [Helm chart](#helm-chart)):

```nix
# apps/gitea.nix
{ nixlab, charts, ... }:

nixlab.chartApp {
  name = "gitea";
  chart = charts.gitea.gitea;
  values = {
    gitea.admin.existingSecret = "gitea-admin";
  };
  host = "git.${nixlab.vars.domain}";
  service = "gitea-http"; # the chart's Service, and its port
  port = 3000;
  backupClaims = [ "data-gitea-0" ];
}
```

`exposure`, `allowFrom`, `calls` and `isolation` work as `webApp`'s (lan by default; the policy covers every pod of the chart, whose components reach each other in their namespace; the chart's webhooks and LoadBalancer Services with `externalTrafficPolicy` Cluster are let in automatically).

## `nixlab.database`

`nixlab.database` gives an app its own PostgreSQL: one pod with a volume (backed up like your apps'), a Service, and a generated password. Put it next to the app:

```nix
# apps/myapp.nix
{ lib, nixlab, ... }:

lib.mkMerge [
  (nixlab.database {
    name = "myapp-db";
    namespace = "myapp";
  })
  (nixlab.webApp {
    name = "myapp";
    # ...
    env = {
      DB_HOST = "myapp-db.myapp.svc";
      DB_USER = "app";
      DB_NAME = "app";
    };
    secretEnv.DB_PASSWORD = {
      secret = "myapp-db";
      key = "password";
    };
  })
]
```

`nix run .#secrets -- sync` generates the password.

The database always has the Secret's password. Postgres itself only reads it when it creates the database, so at every start an init container sets the role's password to the Secret's (`ALTER ROLE`, on a private socket of a server that logs no statements; the password goes from the mounted Secret file into psql, never onto a command line or into a log). A new password (`nixlab secrets set myapp_myapp-db_password --generate`, or a Secret file generated anew) changes the encrypted file, which restarts the database and the apps that read its Secret (their `nixlab.dev/secrets-hash`): they all come back with the new one, nothing to do in the database.

In the app's namespace, the app reaches it (pods of the same namespace always do). A database in a namespace of its own lets in no other pod: name it in the app's `calls` (`calls = [ "myapp-db" ];`), or the app in its `allowFrom` (`allowFrom = [ "myapp" ];`). `isolation = false` opens its namespace to every pod.

## Writing the module yourself

When no helper fits, write the nixidy module directly. A module defines one or more Argo CD applications under `applications.<name>`; each becomes its own app (and directory in the rendered branch). Modules receive:

- `vars`: the settings nixlab derives from your `vars.nix` (its `modules/vars/derived.nix`) (see the table below)
- `charts`: the Helm charts pinned in nixlab and in your `pins/default.nix`, as `charts.<repo>.<chart>` (see [Helm chart](#helm-chart))
- `lib`: nixpkgs' lib
- `nixlab`: the helpers above

### Helm chart

First pin the chart in your repo's `pins/default.nix`, named `"<repo>/<chart>"` (`chart = "...";` only when the chart's name isn't the part after the slash):

```nix
# pins/default.nix
{
  charts = {
    "someorg/myapp" = {
      repo = "https://charts.someorg.example/";
      version = "1.4.2";
    };
  };
}
```

Then `nix run .#fix` (`nixlab fix`) downloads it once and writes its hash into `pins/lock.json` (never edited by hand), and lays `pins/default.nix` out its one way (sorted, one setting a line; comments don't stay). The weekly update keeps it current: a newer release in the same major version is tested and merged by itself, a new major version comes as a pull request. `freeze = true;` holds a chart where it is. An entry with the same name as one of nixlab's (`"traefik/traefik"`, ...) replaces nixlab's pin, e.g. to hold a platform chart back.

Then use it in `apps/myapp.nix`:

```nix
# apps/myapp.nix
{ charts, ... }:

{
  applications.myapp = {
    namespace = "myapp";
    syncWave = 4; # see "Sync waves" below

    helm.releases.myapp = {
      chart = charts.someorg.myapp; # pins/default.nix: charts."someorg/myapp"
      values = {
        replicaCount = 1;
        service.type = "ClusterIP";
      };
    };
  };
}
```

To layer defaults with overrides, merge the values with `lib.recursiveUpdate defaults overrides`.

To change something the chart doesn't expose, filter or edit its rendered objects with `transformer`:

```nix
# apps/myapp.nix, in applications.myapp
helm.releases.myapp = {
  chart = charts.someorg.myapp;
  # drop a hook Job the chart ships
  transformer = lib.filter (obj: !(obj.kind == "Job" && obj.metadata.name == "myapp-cleanup"));
};
```

### Plain resources

When there's no chart, write the resources as Nix attribute sets and pass them through `yamls`. They are parsed into nixidy's typed resources, so typos in field names fail the render instead of being silently ignored by Kubernetes:

```nix
# apps/myapp.nix
{ ... }:

let
  namespace = "myapp";

  deployment = {
    apiVersion = "apps/v1";
    kind = "Deployment";
    metadata = {
      name = "myapp";
      inherit namespace;
    };
    spec = {
      replicas = 1;
      selector.matchLabels.app = "myapp";
      template = {
        metadata.labels.app = "myapp";
        spec.containers = [
          {
            name = "myapp";
            image = "myapp:1.2.3"; # pin a version (or a digest), not :latest
            ports = [ { containerPort = 8080; } ];
          }
        ];
      };
    };
  };

  service = {
    apiVersion = "v1";
    kind = "Service";
    metadata = {
      name = "myapp";
      inherit namespace;
    };
    spec = {
      selector.app = "myapp";
      ports = [
        {
          port = 80;
          targetPort = 8080;
        }
      ];
    };
  };
in
{
  applications.myapp = {
    inherit namespace;
    syncWave = 4;
    yamls = map builtins.toJSON [
      deployment
      service
    ];
  };
}
```

A module can define several applications, and an application can combine `helm.releases` and `yamls`.

### Sync behaviour

Every app auto-syncs, self-heals and prunes by default. To make an app manual-sync (as Longhorn is), opt out:

```nix
# apps/myapp.nix
applications.myapp.syncPolicy.autoSync = {
  enable = false;
  prune = false;
  selfHeal = false;
};
```

PersistentVolumeClaims, CRDs, Namespaces and the Gateway are never pruned or deleted by Argo CD (an env-wide transform in `nixidy.nix` adds `Prune=false,Delete=false`).

Under Argo CD, an app that's no longer rendered (its file removed from `apps/`, or turned off in `vars.nix`) is removed from the cluster with what it deployed. Its volumes, CRDs and namespaces stay. Longhorn opts out: turning it off leaves it in place.

### Sync waves

`syncWave` orders apps inside the app-of-apps: Argo CD waits for each wave to be healthy before starting the next.

| Wave | Apps |
|---|---|
| -2 | cilium |
| -1 | argocd, nixlab-secrets |
| 0 | metallb, longhorn, cilium-config, snapshot-controller |
| 1 | metallb-config, backups, monitoring, volsync, the gateway (traefik or cilium-gateway) |
| 2 | pihole, cert-manager, haproxy |
| 3 | externaldns-pihole, externaldns-cloudflare, cert-manager-issuers, cloudflare-ddns, `nixlab.database` (default) |
| 4 | wireguard, signal-proxy, telegram-proxy, the catalog's apps, your apps (the helpers' default) |
| 5 | each `nixlab.database`'s dump |
| 6 | app-backups |

`nixlab-secrets-apps` (your apps' Secrets) takes the highest wave of all the other apps.

Most apps belong in wave 4.

### Namespaces

An application's namespace defaults to its name; set `namespace = "...";` to change it. Argo CD creates missing namespaces automatically (`CreateNamespace=true`).

### Built-in apps and the platform

nixlab's own apps (the platform, the status page, ...) live in nixlab, not in your repo. To change them, use `overrides.<app>.values` (or `overrides.<app>.releases.<release>`) in `vars.nix` for their Helm values, or a module of your own for anything else: see [Customizing nixlab](./customizing.md).

## The vars available to modules

| Value | Source | Example |
|---|---|---|
| `vars.domain` | `vars.nix` | `"yourdomain.example.com"` |
| `vars.upstreamDns` | `vars.nix` | `"192.168.1.1"` |
| `vars.wireguardUsers` | `vars.nix` | attrset of VPN users |
| `vars.gitRepository`, `vars.renderedBranch` | `vars.nix` | Argo CD source |
| `vars.ipPools.metallb` | `vars.metallbPool` | `"192.168.1.192/26"` |
| `vars.ipPools.gateway` | `vars.gateway.address` | `"192.168.1.193"` (`null` when not set: it's needed only with the gateway on) |
| `vars.ipPools.dns` / `vars.dns.address` | `vars.dns.address` | `"192.168.1.250"` (`null` when not set: it's needed only with DNS on) |
| `vars.ipPools.wireguard` | `vars.wireguardIp` | `"192.168.1.194"` (`null` when not set: it's needed only with the VPN on) |
| `vars.namespaces.<name>` | `vars/derived.nix` | `"monitoring"` |
| `vars.tls.defaultIssuer` | `vars/derived.nix` | `"letsencrypt-prod"` (`"homelab-ca"` without Cloudflare) |
| `vars.tls.stagingIssuer` | `vars/derived.nix` | `"letsencrypt-staging"` |
| `vars.versions.pihole` | `vars/derived.nix` | `"2025.11.1"` |
| `vars.defaultReplicas` | `vars/derived.nix` | `1` |

## Debugging

- **Render fails in CI or locally:** nixidy validates resources against the Kubernetes schema. An error like `The option ... spec.template.spec.foo does not exist` means a misspelled or misplaced field.
- **App OutOfSync or Degraded:** `kubectl -n argocd get application myapp -o yaml` (see `status.conditions` and `status.operationState`), or the Argo CD UI (`https://argocd.<domain>`).
- **What the app says:** `nixlab logs myapp` (`-f` to follow, `--since 1h`): its containers' logs on Kubernetes (a NixOS image's journal too), its unit's journal natively (`nixlab logs myapp <unit>` for another of its units).
- **Secret missing:** `nixlab secrets list` shows what's not set. In the cluster, `kubectl -n argocd get application nixlab-secrets-apps` (Argo CD) or `flux get kustomization nixlab-secrets-apps` (Flux) says why it didn't apply.
