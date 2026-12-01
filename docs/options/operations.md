# Backups and monitoring

Backups of your volumes, and alerts when something goes wrong. All of these go in `vars.nix`.

<!-- Generated from modules/vars/options.nix (nix build .#options-doc): don't edit by hand. -->


## `backups`

Backups of the volumes (docs: Backups). More in the [guide](../backups.md), including settings not listed here.

- **`backups.apps.enable`**: Back up each app's volumes.
  <br>*boolean*, default `false`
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

Prometheus, Alertmanager and (full flavor) Grafana (docs: Monitoring). More in the [guide](../monitoring.md), including settings not listed here.

- **`monitoring.alerts.deadMansSwitch.enable`**: Send it.
  <br>*boolean*, default `false`
- **`monitoring.alerts.discord.enable`**: Send alerts there.
  <br>*boolean*, default `false`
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
- **`monitoring.alerts.ntfy.enable`**: Send alerts there.
  <br>*boolean*, default `false`
- **`monitoring.alerts.telegram.chatId`**: The chat's ID, a number (a group's is negative). Needed with enable.
  <br>*signed integer*, default `0`
- **`monitoring.alerts.telegram.enable`**: Send alerts there.
  <br>*boolean*, default `false`
- **`monitoring.alerts.webhook.enable`**: Send alerts there.
  <br>*boolean*, default `false`
- **`monitoring.enable`**: Run monitoring.
  <br>*boolean*, default `false`
- **`monitoring.flavor`**: "light" (Prometheus and Alertmanager, ~0.5 GB RAM) or "full" (adds the operator and Grafana, ~1.5 GB).
  <br>*one of "light", "full"*, default `"light"`
- **`monitoring.retention`**: How long Prometheus keeps metrics.
  <br>*string*, default `"15d"`
- **`monitoring.storage`**: Prometheus' volume size.
  <br>*string*, default `"20Gi"`


