# Backups and monitoring

Backups of your volumes, alerts when something goes wrong, and what a removed app leaves behind. All of these go in `vars.nix`.

<!-- Generated from modules/vars/options.nix (nix build .#options-doc): don't edit by hand. -->


## `backups`

Backups of the volumes (docs: Backups). More in the [guide](../backups.md).

- **`backups.appendOnly`**: The cluster's S3 keys can't delete backups: create backup_s3_* without delete rights (docs: Backups), and old backups are pruned from the master, with a second key (backup_prune_s3_*) the cluster never gets. Needs an nfs:// target if Longhorn backs up (it prunes its own backups).
  <br>*boolean*, default `false`
- **`backups.apps`**: Per-app backups: each app's volumes on their own, with restic, to the S3 target (or the off-site one). Independent of Longhorn's (backups.enable), so they work on one machine too.
- **`backups.apps.enable`**: Back up each app's volumes.
  <br>*boolean*, default `false`
- **`backups.apps.retain`**: Which backups are kept.
- **`backups.apps.retain.daily`**: The newest of each of this many days.
  <br>*unsigned integer, meaning &gt;=0*, default `7`
- **`backups.apps.retain.monthly`**: Of months.
  <br>*unsigned integer, meaning &gt;=0*, default `6`
- **`backups.apps.retain.weekly`**: Of weeks.
  <br>*unsigned integer, meaning &gt;=0*, default `4`
- **`backups.apps.retain.within`**: Every backup of this last stretch (a restore as of an earlier one the same day needs it).
  <br>*string*, default `"7d"`
- **`backups.apps.schedule`**: When (cron, UTC: unlike the others, not the nodes' time zone).
  <br>*string*, default `"15 2 * * *"`
- **`backups.apps.volumes`**: More volumes than the apps' own: &lt;namespace&gt;/&lt;claim&gt;.
  <br>*list of &lt;namespace&gt;/&lt;claim&gt;*, default `[ ]`
- **`backups.dumpSchedule`**: When databases are dumped (pg_dump) for the backup (cron, in the nodes' time zone).
  <br>*string*, default `"30 1 * * *"`
- **`backups.enable`**: Back up every Longhorn volume.
  <br>*boolean*, default `false`
- **`backups.etcd`**: The control plane's snapshots (k3s' etcd) to the S3 target (or the off-site one), under &lt;path&gt;/etcd. Masters with etcd only (not profile = "single": SQLite).
- **`backups.etcd.enable`**: Take them when backups (or per-app backups) go to S3.
  <br>*boolean*, default `true`
- **`backups.etcd.retain`**: How many snapshots of each master the bucket keeps.
  <br>*unsigned integer, meaning &gt;=0*, default `28`
- **`backups.etcd.schedule`**: When (cron, in the nodes' time zone).
  <br>*string*, default `"0 */6 * * *"`
- **`backups.immutable`**: Object Lock on the bucket (docs: Backups): you turn it on when you create the bucket.
- **`backups.immutable.days`**: How long each object version is locked (0: no Object Lock). The off-site copy sets it on what it uploads; for the rest it's the bucket's default retention.
  <br>*unsigned integer, meaning &gt;=0*, default `0`
- **`backups.maintenance`**: The master's backup maintenance: checks the repositories (restic check), counts what's off-site, and with appendOnly prunes.
- **`backups.maintenance.schedule`**: When (systemd calendar, in the nodes' time zone): after the nightly backups and upgrades.
  <br>*string*, default `"*-*-* 07:00:00"`
- **`backups.offsite`**: A copy of an nfs:// target's backups in S3.
- **`backups.offsite.enable`**: Copy the backups off-site.
  <br>*boolean*, default `false`
- **`backups.offsite.s3Endpoint`**: An S3-compatible service's endpoint for it (empty: AWS).
  <br>*string*, default `""`
- **`backups.offsite.schedule`**: When (cron, in the nodes' time zone).
  <br>*string*, default `"0 5 * * *"`
- **`backups.offsite.target`**: Where to: s3://&lt;bucket&gt;@&lt;region&gt;/&lt;path&gt;.
  <br>*string*, default `""`
- **`backups.retain`**: How many backups of each volume Longhorn keeps.
  <br>*unsigned integer, meaning &gt;=0*, default `14`
- **`backups.s3Endpoint`**: An S3-compatible service's endpoint for the target (empty: AWS).
  <br>*string*, default `""`
- **`backups.schedule`**: When Longhorn backs up (cron, in the nodes' time zone).
  <br>*string*, default `"0 2 * * *"`
- **`backups.target`**: Where Longhorn backs up to: s3://&lt;bucket&gt;@&lt;region&gt;/&lt;path&gt; or nfs://&lt;host&gt;:/&lt;path&gt;.
  <br>*string*, default `""`


## `monitoring`

Prometheus, Alertmanager and (full flavor) Grafana (docs: Monitoring). More in the [guide](../monitoring.md).

- **`monitoring.alertmanager.ui`**: Alertmanager's web UI (alerts and silences: it can silence them) at https://alertmanager.&lt;domain&gt; (on Kubernetes; docs: Services, "The platform's web UIs").
- **`monitoring.alertmanager.ui.enable`**: Route it.
  <br>*boolean*, default `true`
- **`monitoring.alertmanager.ui.exposure`**: Who can reach it: "lan" (your LAN and the VPN), "vpn" (only VPN users), "public" (anyone) or "none" (no route). Default: "lan" behind the login with single sign-on (sso.enable, with Traefik), otherwise "vpn" for the admin group ("none" without the VPN). Never "public" without the login: it has no login of its own.
  <br>*null or one of "public", "lan", "vpn", "none"*, default `null`
- **`monitoring.alertmanager.ui.login`**: Behind nixlab's login (with exposure "lan" or "public"): single sign-on through Dex, letting in the admin group's VPN users (they log in over the VPN once; the session then works on your LAN too). Needs sso.enable and Traefik. Default: on when those are.
  <br>*null or boolean*, default `null`
- **`monitoring.alertmanager.ui.vpnGroups`**: With exposure = "vpn": only these VPN groups' users get in. Default: [ "admin" ].
  <br>*null or (list of string)*, default `null`
- **`monitoring.alerts`**: Where alerts go (docs: Monitoring).
- **`monitoring.alerts.deadMansSwitch`**: A dead man's switch: an always-firing alert to a service that warns when it stops.
- **`monitoring.alerts.deadMansSwitch.enable`**: Send it.
  <br>*boolean*, default `false`
- **`monitoring.alerts.discord`**: A Discord channel (its webhook in the secrets).
- **`monitoring.alerts.discord.enable`**: Send alerts there.
  <br>*boolean*, default `false`
- **`monitoring.alerts.email`**: Email.
- **`monitoring.alerts.email.enable`**: Send alerts there.
  <br>*boolean*, default `false`
- **`monitoring.alerts.email.from`**: From this address.
  <br>*string*, default `""`
- **`monitoring.alerts.email.smarthost`**: Through this SMTP server, host:port.
  <br>*string*, default `""`
- **`monitoring.alerts.email.to`**: To this address.
  <br>*string*, default `""`
- **`monitoring.alerts.email.username`**: Its login.
  <br>*string*, default `""`
- **`monitoring.alerts.ntfy`**: An ntfy topic (its URL in the secrets).
- **`monitoring.alerts.ntfy.enable`**: Send alerts there.
  <br>*boolean*, default `false`
- **`monitoring.alerts.telegram`**: A Telegram chat.
- **`monitoring.alerts.telegram.chatId`**: The chat's ID, a number (a group's is negative). Needed with enable.
  <br>*signed integer*, default `0`
- **`monitoring.alerts.telegram.enable`**: Send alerts there.
  <br>*boolean*, default `false`
- **`monitoring.alerts.webhook`**: A webhook (its URL in the secrets).
- **`monitoring.alerts.webhook.enable`**: Send alerts there.
  <br>*boolean*, default `false`
- **`monitoring.enable`**: Run monitoring.
  <br>*boolean*, default `false`
- **`monitoring.flavor`**: "light" (Prometheus and Alertmanager, ~0.5 GB RAM) or "full" (adds the operator and Grafana, ~1.5 GB).
  <br>*one of "light", "full"*, default `"light"`
- **`monitoring.node`**: Without Kubernetes: the node that runs Prometheus and Alertmanager, by its key in nodes or its hostname (default: the first master). It scrapes every node's exporters, which accept its address only. Ignored with Kubernetes (k3s schedules it), with a warning.
  <br>*null or string*, default `the first master (by hostname)`
- **`monitoring.prometheus.ui`**: Prometheus' web UI (queries, targets, rules) at https://prometheus.&lt;domain&gt; (on Kubernetes; docs: Services, "The platform's web UIs").
- **`monitoring.prometheus.ui.enable`**: Route it.
  <br>*boolean*, default `true`
- **`monitoring.prometheus.ui.exposure`**: Who can reach it: "lan" (your LAN and the VPN), "vpn" (only VPN users), "public" (anyone) or "none" (no route). Default: "lan" behind the login with single sign-on (sso.enable, with Traefik), otherwise "vpn" for the admin group ("none" without the VPN). Never "public" without the login: it has no login of its own.
  <br>*null or one of "public", "lan", "vpn", "none"*, default `null`
- **`monitoring.prometheus.ui.login`**: Behind nixlab's login (with exposure "lan" or "public"): single sign-on through Dex, letting in the admin group's VPN users (they log in over the VPN once; the session then works on your LAN too). Needs sso.enable and Traefik. Default: on when those are.
  <br>*null or boolean*, default `null`
- **`monitoring.prometheus.ui.vpnGroups`**: With exposure = "vpn": only these VPN groups' users get in. Default: [ "admin" ].
  <br>*null or (list of string)*, default `null`
- **`monitoring.retention`**: How long Prometheus keeps metrics.
  <br>*string*, default `"15d"`
- **`monitoring.storage`**: Prometheus' volume size.
  <br>*string*, default `"20Gi"`


## `cleanup`

What a removed app leaves behind: its volumes and backups. Unused namespaces nixlab made, and Pi-hole records of names no route has, go by themselves. More in the [guide](../troubleshooting.md#after-removing-an-app).

- **`cleanup.backups`**: A removed app's backups: its per-app restic repositories (backups.apps), Longhorn's backups of its deleted volumes (backups.enable). The RemovedAppBackups alert lists them.
- **`cleanup.backups.afterDays`**: How old a removed app's newest backup is before its backups may be deleted.
  <br>*positive integer, meaning &gt;0*, default `30`
- **`cleanup.backups.delete`**: Delete them once their newest backup is afterDays old (never with backups.immutable: Object Lock forbids it). Off: you delete them.
  <br>*boolean*, default `false`
- **`cleanup.volumes`**: A removed app's volumes (Kubernetes): the OrphanedVolume alert names each one a day after its app went.
- **`cleanup.volumes.afterDays`**: How long a removed app's volume stays before it may be deleted.
  <br>*positive integer, meaning &gt;0*, default `14`
- **`cleanup.volumes.delete`**: Delete them afterDays after their app went, each once a final per-app backup of it succeeded (backups.apps; without per-app backups, never). Off: you delete them (or keep one: kubectl annotate pvc &lt;name&gt; nixlab.dev/keep=true).
  <br>*boolean*, default `false`


