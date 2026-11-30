<!-- Generated from catalog/ by catalog/page.nix: don't edit by hand.
     Regenerate: nix build .#checks.x86_64-linux.catalog-reference -o result && cp result docs/catalog.md -->
# App Catalog

Popular self-hosted apps, each turned on with one line in `vars.nix`:

```nix
apps.jellyfin.enable = true;
```

Each app is then at `https://<name>.<domain>` through the gateway (or the `host` you give it), with its data kept and backed up like any app. How it runs follows your lab:

- **With Kubernetes** (`kubernetes.enable`, the default): as a pod, with failover and replicated storage.
- **Without Kubernetes:** natively, as a NixOS service on your first master (or the `node` you give it).

Either way it's the same NixOS configuration: on Kubernetes, nixlab turns the app's NixOS service into a container image (built on your nodes, from the same package and settings; no registry), with its data at the same paths. So the same version runs both ways, your settings apply to both, and switching an app is moving its data (`nixlab move-app`). It updates with nixpkgs.

`apps.<name>.runtime` picks the other one for an app (e.g. a native Jellyfin on the node with the GPU, in a Kubernetes lab). An app that runs only natively runs natively next to k3s by itself (no failover: `nixlab status` notes it); one that runs only on Kubernetes needs `kubernetes.enable`.

Every app here is tested: it comes up, answers over HTTPS through the gateway, and again after a restart (`vm-catalog-*`).

| Setting | What it does |
|---|---|
| `apps.<name>.enable` | Run it. |
| `apps.<name>.host` | Where it's reached (default `<name>.<domain>`). |
| `apps.<name>.runtime` | `"kubernetes"` or `"native"` (default: kubernetes when the lab runs k3s). |
| `apps.<name>.node` | The node it runs on, by hostname (natively: default the first master; on Kubernetes: pins it). |
| `apps.<name>.nixos` | Any NixOS setting for its service, over the catalog's (below), either way it runs. |
| `apps.<name>.exposure` | Who can reach it: `"public"` (anyone), `"lan"` (your LAN and the VPN), `"vpn"` (only VPN users, through the VPN: needs `vpn.enable`) or `"none"` (no route). Default: the app's own (the "Reached by" column below), or `"public"` for a host under one of `edge.domains`. See [Who can reach an app](./adding-charts.md#who-can-reach-an-app-exposure). |
| `apps.<name>.vpnGroups` | With `exposure = "vpn"`: only these VPN groups' users (`[ "family" ]`); default every VPN user. |
| `apps.<name>.auth` | `true`: a login page in front ([vars.nix `auth`](./adding-charts.md#requiring-a-login)), on Kubernetes. For apps without a login of their own, reached only from a browser. |
| `apps.<name>.sso` | For the apps with "yes" in the SSO column: with [single sign-on](./sso.md) (`sso.enable`), on Kubernetes, the app signs VPN users in through it, set up by nixlab (its client registered with Dex, its secret generated). On by default there; `false` turns it off. |

### Changing anything else

`apps.<name>.nixos` is merged into the app's NixOS service (natively on its node, or into its image on Kubernetes), and wins over the catalog's values (which are defaults), so you set only what you want different:

```nix
apps.vaultwarden = {
  enable = true;
  nixos.services.vaultwarden.config = { SMTP_HOST = "smtp.example.com"; SMTP_FROM = "vault@example.com"; };
};
```

The options are the app's NixOS module's (search them at [search.nixos.org/options](https://search.nixos.org/options)). For anything beyond settings: natively, a NixOS module of your own in `flake.nix` (`extraNixosModules`); for the Kubernetes objects, an app module of your own in `apps/` (it can set `applications.<name>`).

### What changes on Kubernetes

On Kubernetes, the app's systemd units run in one container, under a small supervisor that does what systemd would: each unit as its own user and group, with its environment, credentials, state directories, setup steps and timers, in order. What systemd enforces per unit beyond that, the container replaces with its own isolation. These unit settings aren't applied (and nor is any other setting not listed among those applied: `Type`, `ExecCondition`, `ExecStart`, `ExecStartPre`, `ExecStartPost`, `User`, `Group`, `DynamicUser`, `UMask`, `WorkingDirectory`, `Environment`, `EnvironmentFile`, `LoadCredential`, `SetCredential`, `StateDirectory`, `StateDirectoryMode`, `CacheDirectory`, `CacheDirectoryMode`, `LogsDirectory`, `LogsDirectoryMode`, `RuntimeDirectory`, `RuntimeDirectoryMode`, `ConfigurationDirectory`, `ConfigurationDirectoryMode`, `Restart`, `RemainAfterExit`, `TimeoutSec`, `TimeoutStartSec`, `PIDFile`, `PermissionsStartOnly`, `AmbientCapabilities`):

| Settings | What holds instead |
|---|---|
| `ProtectSystem`, `ProtectHome`, `ReadWritePaths`, `ReadOnlyPaths`, `InaccessiblePaths`, `PrivateTmp`, `PrivateMounts`, `MountAPIVFS`, `TemporaryFileSystem`, `RuntimeDirectoryPreserve` | The container has a filesystem of its own (the app's store paths and its volumes, nothing of the node's): a unit can write wherever its user's permissions allow there, and only its volumes are kept. |
| `PrivateDevices`, `DeviceAllow`, `DevicePolicy` | The container sees only the runtime's basic devices (/dev/null, /dev/zero, /dev/urandom, ...), never the node's. |
| `ProtectKernelTunables`, `ProtectKernelModules`, `ProtectKernelLogs`, `ProtectControlGroups`, `ProtectClock`, `ProtectHostname`, `ProtectProc`, `ProcSubset`, `PrivateUsers`, `RestrictNamespaces`, `LockPersonality`, `MemoryDenyWriteExecute`, `RestrictRealtime`, `RemoveIPC` | The container runtime's isolation applies to every unit instead (its own namespaces, a read-only /sys and /proc/sys, no kernel modules or logs, no clock changes), not each unit's finer restrictions. |
| `SystemCallFilter`, `SystemCallArchitectures`, `SystemCallErrorNumber`, `RestrictAddressFamilies` | The pod's RuntimeDefault seccomp profile filters every unit's system calls, in place of each unit's own filter. |
| `NoNewPrivileges`, `RestrictSUIDSGID`, `CapabilityBoundingSet` | Every unit runs without privilege escalation (the container's allowPrivilegeEscalation: false, as NoNewPrivileges=yes), whether it asks or not. Capabilities are the container's default set (the supervisor runs as root and switches to each unit's user): a unit running as root keeps that set whatever its CapabilityBoundingSet, and AmbientCapabilities outside it aren't granted. |
| `LimitNOFILE`, `LimitNPROC`, `LimitCORE`, `Nice`, `CPUQuota`, `MemoryMax`, `MemoryHigh`, `TasksMax`, `OOMScoreAdjust`, `IOSchedulingClass`, `Slice` | The container's limits (its resources) apply to the app as a whole. |
| `SuccessExitStatus`, `RestartSec`, `Condition*` | A unit's exit is a success only with status 0; a unit that fails restarts the whole app (Kubernetes restarts the pod); every unit starts, whatever its Condition*/Assert* settings. |
| `ExecReload`, `KillMode`, `KillSignal`, `WatchdogSec` | The units stop with the app, each sent SIGTERM (as the pod stops), and are never reloaded: a change makes a new image, and a new pod. No watchdog: Kubernetes' probes watch the app. |

## Development

| App | What it is | Runs | Reached by | SSO | Its own settings |
|---|---|---|---|---|---|
| [forgejo](https://forgejo.org) | Git hosting (Forgejo), with pull mirrors of other repositories if you list them. | native, kubernetes | lan | yes | `mirrors`: Repositories to keep mirrored, as clone URLs (default [ ]: none), e.g. [ "https://github.com/thatbagu/nixlab" ]. They're owned by the account "nixlab", whose password is in /var/lib/forgejo/nixlab-admin-password., `signups`: Let new accounts sign up (default false: the nixlab account, an admin, makes them; with single sign-on, VPN users still get one when they sign in through it). |

## Files

| App | What it is | Runs | Reached by | SSO | Its own settings |
|---|---|---|---|---|---|
| [nextcloud](https://nextcloud.com) | Files, calendar and contacts (Nextcloud), with its PostgreSQL and Redis inside the app. The account "admin" has the password in /var/lib/nextcloud/admin-password. See [nextcloud](./nextcloud.md). | native, kubernetes | vpn | yes | `dataSize`: The size of its files' volume on Kubernetes (default "50Gi"). |

## Media

| App | What it is | Runs | Reached by | SSO | Its own settings |
|---|---|---|---|---|---|
| [jellyfin](https://jellyfin.org) | Stream your movies, shows and music to any device. | native, kubernetes | lan |  |  |

## Monitoring

| App | What it is | Runs | Reached by | SSO | Its own settings |
|---|---|---|---|---|---|
| [uptime-kuma](https://github.com/louislam/uptime-kuma) | Watch your sites and services, with notifications when one goes down. | native, kubernetes | lan |  |  |

## Privacy

| App | What it is | Runs | Reached by | SSO | Its own settings |
|---|---|---|---|---|---|
| [signal-proxy](https://github.com/signalapp/Signal-TLS-Proxy) | A Signal TLS proxy at signal.&lt;domain&gt;, for people where Signal is blocked (needs Cloudflare). | kubernetes | public |  |  |
| [telegram-proxy](https://github.com/9seconds/mtg) | A Telegram proxy on port 443, disguised as HTTPS, for people where Telegram is blocked. | kubernetes | public |  |  |

## Security

| App | What it is | Runs | Reached by | SSO | Its own settings |
|---|---|---|---|---|---|
| [vaultwarden](https://github.com/dani-garcia/vaultwarden) | Password manager, compatible with the Bitwarden apps. | native, kubernetes | vpn | yes | `signups`: Let new accounts sign up (default false: anyone who finds the page could otherwise make one). For your first account, set it true, push, sign up, then remove it. |
