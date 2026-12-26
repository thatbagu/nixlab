# Switching Runtimes

This page is for moving an app between Kubernetes and native: what happens to its data, how to say a switch can't carry some data, and your own steps around a switch.

## Switching an app between Kubernetes and native

Change `apps.<name>.runtime` (or your `nixlab.app`'s `runtime`) and push: the lab converges, and the app's data follows. There's no command to run.

**What's needed:** per-app backups to S3 (`backups.apps.enable`, with an S3 target or off-site target: see [Backups](./backups.md#per-app-backups)), which is how the data goes across, and Kubernetes. For your own `nixlab.app`, a `node` too (where its native side is), and an `image` (so it can run on Kubernetes). A catalog app is handed over when it can run either way in your lab: an entry with a Kubernetes side of its own, or one allowed as a NixOS image (`nixosImage = true`). Without per-app backups, the build warns that switching such an app's runtime won't carry its data (`fresh = true` says that's fine).

**What happens.** Both runtimes keep an app's data in the same restic repositories, one per state path, named after its volume on Kubernetes (see [the layout](./backups.md#the-repositories-layout)). The build can't know an app's history, so each side always has its step, which acts only when it has something to do:

1. **The side it leaves hands its data over** while it still has it. On Kubernetes, a Job in the app's namespace (`<app>-handover-<hash>`) mounts the volumes the app left (they're kept), waits two minutes for the app's last pod to stop, and takes a final snapshot of each. Natively, a unit on the app's former node (`nixlab-handover-retire-<app>`, at once and every 15 minutes) does the same with its data in `/persist` (with `stateOn = "nas"`: the NAS node, from its pool). Then it writes the app's marker, `<namespace>-<app>.handover` next to the repositories, naming the snapshots, and stamps each path `.nixlab-retired`, so it's handed over once.
2. **The side it reaches takes it over** before the app starts. On Kubernetes, the init container `nixlab-handover` in the app's pod (VolSync's image: restic). Natively, `nixlab-handover-<app>`, a unit the app's own unit requires. With the marker waiting for it, it restores each snapshot into the app's paths (natively at their `volumes.<name>.native` paths: a `DynamicUser`'s under `/var/lib/private`, given back to the service), and marks the marker taken. When its paths are empty and the data may be elsewhere (the marker points to the other side, there are backups but no marker, or S3 can't be read to tell), it waits for step 1, looking again every 15 seconds, and **never starts the app empty**: after 30 minutes it holds, saying why (`NixlabHandoverWaiting`, with the reason), and goes on looking, less often. Natively the unit fails and systemd starts it again, a minute later, then up to every 15 minutes; on Kubernetes the init container keeps waiting. Once the data comes, it restores it and the app starts. To start it empty anyway, set `fresh = true`, or put data in its paths.
3. A side that starts with data of its own, or a new app, writes the marker once to say the data lives there, so the other side knows to wait for it. A new app is one whose repositories restic says don't exist; any other error reading them, such as S3 refusing the keys or not answering, counts as "can't read", and it waits as above. If the marker can't be written, the app starts anyway, its data being there, but the run counts as failed (`NixlabHandoverStuck` natively, if it isn't fixed), and its next run writes it.

**Nothing is restored over data.** The takeover restores only into empty paths, or retired ones (their old data from before is set aside in `.nixlab-retired-<id>/` in the same path). If a path has data of its own while a [handover](./glossary.md#handover) waits for it, or its data is older than a handover the other side took, that's a **conflict**: the app doesn't start (natively its unit fails; on Kubernetes the pod's init container fails), nothing is overwritten, and `NixlabHandoverConflict` fires. Resolve it by choosing a side:

- keep the data the app has on the side it now runs on: delete the other side's copy (its volume, or its directory in `/persist`), and delete the marker repository (`restic`'s `<target>/volsync/<namespace>-<app>.handover`, from the bucket); or set `fresh = true`.
- keep the other side's: empty the app's paths on this side (stop it first), then restart it (`systemctl restart nixlab-handover-<app>`, or delete the pod): it takes the handover.

**A step that fails** (S3 down, a restore error) is tried again. Natively, by systemd, 30 seconds to a minute later, then less often. On Kubernetes, the retire Job up to 6 times (no run past 6 hours), and the takeover's init container as the pod restarts it. A failing takeover doesn't start the app. `NixlabHandoverStuck` fires for a step that keeps failing. A retire Job is deleted a day after it finished, and run again by the [GitOps](./glossary.md#gitops) controller (a done one does nothing; a failed one tries again).

**Old data stays.** The side the app left keeps its copy, stamped, unless `apps.<name>.keepOldData = false` (`keepOldData = false;` on a `nixlab.app`): then that side deletes it once the other has taken it over (the Job waits up to two hours; the node's unit checks every 15 minutes). Its volumes on Kubernetes are kept either way, as every volume is when its app goes.

**Data on the NAS** (`stateOn = "nas"`, your `nixlab.app`s natively): moving between nodes needs nothing, as before (only the mount moves). Kubernetes keeps state on its own volumes, so a runtime switch copies it like any app's: keep `stateOn = "nas"` while the app runs on Kubernetes (it's ignored there but says where its native data is), and the NAS node hands it over from its pool.

**Entries that can't be carried** (`move.enable = false`, or one switch's `move."<from>-><to>".enable = false`: see [Switches](#switches-move)): running one on the side it doesn't run on by default is refused, naming the app, the switch and its reason, unless you set `apps.<name>.fresh = true`. It then starts afresh there, and its data on the other side stays. `fresh = true` turns the handover off for any app.

**Watching it:** `nixlab status` lists handovers in progress (a node's takeover or retire step that isn't simply done, a takeover waiting in a pod, a retire Job not done). Natively, `/run/nixlab/handover/<app>.<step>` says what each step last did, and with monitoring on, the nodes write `nixlab_handover_waiting` (with its `reason`), `nixlab_handover_conflict` and `nixlab_handover_failed`. On Kubernetes, `kubectl -n <app> logs <pod> -c nixlab-handover` and `kubectl -n <app> logs job/<app>-handover-<hash>`.

**Not covered yet:** entries from a Helm chart (their volumes are the chart's), and `migrate` steps.

## Moving a native app between nodes

The same [handover](./glossary.md#handover) carries an app's data between two native nodes, not only between native and Kubernetes: change `apps.<name>.node` (or your `nixlab.app`'s `node`) and push. There's no command to run, and nothing extra to turn on: it needs the same per-app backups to S3 as a runtime switch, and it works with no Kubernetes in the lab at all (see [Without Kubernetes](./without-kubernetes.md#moving-an-app-between-machines)).

**What happens** is exactly steps 1-3 above, between the node it leaves and the node it reaches instead of between native and Kubernetes: the old node's `nixlab-handover-retire-<app>` unit (at once and every 15 minutes, while the app isn't assigned to it any more) takes a final snapshot once the app has stopped there and writes the marker naming the new node; the new node's `nixlab-handover-<app>` unit restores it before the app starts. The marker and conflict rules are the same (a path with data of its own while a handover waits for it is a conflict; nothing is ever restored over live data), and so is `nixlab status`'s visibility. Moving an app back later works the same way, in the other direction.

**The old node must be up to retire the app.** If it's down (or gone for good), nothing hands the data over: the new node's takeover waits, then holds (`NixlabHandoverWaiting`/`NixlabHandoverStuck`), and **never starts the app empty**. Bring the old node back to let it retire normally, or, if it's gone for good, restore the app's latest backup onto the new node yourself (`nixlab restore <app>`, see [Restoring one app](./backups.md#restoring-one-app)) and then clear the stale marker the same way as any other conflict (above): delete the marker repository (`<target>/volsync/<namespace>-<app>.handover`), or set `apps.<name>.fresh = true` for that one move.

**Data on the NAS** (`stateOn = "nas"`) needs none of this: moving the app to another node only moves the mount, as it always did.

### Switches (`move`)

A switch is a pair of an app's forms, `"<from>-><to>"`: `native` (a NixOS module, or your `nixlab.app`'s image under Podman) and one of its Kubernetes forms, `image`, `chart` or `nixos-image` (its NixOS configuration as an image). An entry with an image or a chart and a NixOS form can make `native->image` (or `native->chart`), `native->nixos-image`, and each one back. Your `nixlab.app` makes `native->image` and `image->native`. A change between two Kubernetes forms (Nextcloud's `kubernetesSide`) isn't a runtime switch: its data isn't handed over.

Every switch carries the data unless the overrides say otherwise:

```nix
# catalog/handover/<name>.nix: native <-> its chart isn't carried;
# native <-> its NixOS image is (the same layout on both sides).
move."native->chart" = { enable = false; reason = "a different layout on the chart's side"; };
move."chart->native" = { enable = false; reason = "a different layout on the chart's side"; };
```

`move = { enable = false; reason; }` is the shorthand for every switch; a switch's own entry wins over it. A refused switch is a build error naming the app, the switch and its reason: for a catalog app, when you run it on the side it doesn't by default, or ask for its opt-in Kubernetes side; for your `nixlab.app`, whenever it runs. Set `fresh = true` instead: it starts afresh there, its data on the other side staying. A name in `move` that isn't one of the app's switches is refused, with the list of those it has.

### Hooks and conversions

Two ways to write what a switch does beyond restoring the same files, the same for a [catalog entry](./glossary.md#catalog-entry) (`catalog/handover/<name>.nix`, `apps.<name>.handover`) and your `nixlab.app` (its `handover`):

**`convert`**: data that isn't the same files on both sides, in some volumes (`volumes = [ "<volume>" ]`). The side it leaves runs `dump` in each one's directory (the app stopped), into `.nixlab-convert/`, which its snapshot carries in place of `exclude`. The side it reaches runs `load` there after the restore, before the app starts. `packages = pkgs: [ ... ]` are on `PATH` natively; on Kubernetes they run in `image` (with `/bin/sh`). `handover.sqlite { volume; files; }` and `handover.postgres { volume; }` are ready-made ones. One direction, or one switch, can have its own `dump`, `load` and `exclude` over the shared ones: `convert.toKubernetes`/`convert.toNative`, or `convert."native->chart"` (a switch's wins over its direction's; with none of them, that way has no conversion).

**`hooks`**: your own shell at five fixed points of every switch that hands data over:

| Hook | Runs on | When |
|---|---|---|
| `retire.running` | the side it leaves | **while the app is still up there**, before anything stops it (see below: this is the only one of the five that is) |
| `retire.before` | the side it leaves | when it has data to hand over, before a conversion's dump and the snapshots (the app is already stopped there: the switch removed it) |
| `retire.after` | the side it leaves | after the snapshots, the marker and the `.nixlab-retired` stamps (before `keepOldData = false` deletes anything) |
| `takeover.before` | the side it reaches | after the restore (and a conversion's load), the files given to their owner, before the app starts |
| `takeover.after` | the side it reaches | after the app starts (natively, a unit after the app's; on Kubernetes, a Job after its workload: with Argo CD in a later sync wave, once it's healthy; with Flux or without GitOps, next to it, so wait for the app in the hook) |

Each is a string of shell (POSIX `sh`, run under `set -eu`), the same on both sides, or `{ native = "..."; kubernetes = "..."; }` for each side's own (a side left out has none). Natively one can also be a script (`pkgs.writeShellScript ...`, as `native`: its store path isn't in a Kubernetes container). It gets:

| Variable | |
|---|---|
| `APP` | the app's name |
| `SIDE` | where it runs: `native` or `kubernetes` |
| `HOOK` | `retire.running`, `retire.before`, `retire.after`, `takeover.before` or `takeover.after` |
| `DIRECTION` | `toKubernetes` or `toNative` |
| `FROM`, `TO` | the switch's forms: `native`, `image`, `chart`, `nixos-image` (branch on them for one switch's own steps) |
| `HANDOVER_ID` | the handover's id (`<time>-<side it left>`; empty in `retire.before` and `retire.running`, before there is one) |
| `VOLUMES` | its volumes' names, space-separated (empty for `retire.running` on Kubernetes: see below) |
| `VOLUME_<NAME>` | each volume's data directory on this side (its name in capitals, other characters `_`: `var-lib-nextcloud` is `VOLUME_VAR_LIB_NEXTCLOUD`; none for `retire.running` on Kubernetes) |

The working directory is `/`: use the `VOLUME_*` paths.

**`retire.running` is different.** The other four only ever run once the switch has already taken the app down on the side it leaves (natively, the unit that would run them is gone with it; on Kubernetes, the app's workload is pruned before the retire Job's wave runs). `retire.running` exists to act on the app *while it's still serving*, e.g. to turn on its own maintenance mode or flush something it would rather not lose, before anything stops it:

- **Natively**, it's the `ExecStop` of a companion unit next to the app's own (`nixlab-handover-running-<app>`), ordered `After=` the app's unit: systemd stops units in the reverse of their start order (`man systemd.unit`), so starting after the app means stopping before it. It runs on every stop of the app's unit for as long as that companion exists (which is for as long as this generation runs the app natively) — a genuine runtime switch, but also a plain `systemctl restart` or a reboot. Nothing here can tell those apart before the new generation is in place, since switch-to-configuration stops units using the generation that's being left, which knows nothing of what's coming. Read your own app's state (or `$HANDOVER_ID`/the marker, if you need to) if you only want to act on a real handover.
- **On Kubernetes**, it's a Job of its own, in the sync wave ahead of everything else in the app (the same one the takeover's claims use): Argo CD waits for it to be healthy before the next wave prunes the app's workload (the same ordering the retire Job's own wave already depends on: `pruneLast = false`, in "Switching an app between Kubernetes and native" above). Because the app's pod hasn't been pruned yet, it still has the claims mounted (`ReadWriteOnce`): this hook's container mounts none of them, and gets no `VOLUME_*`. Reach the app over its own Service (e.g. its health endpoint, or its own maintenance-mode API) if it needs to touch live state.

Either way it runs once per generation. There's no `.nixlab-hook-<hook>` pending marker: natively the companion unit itself gives it "once"; on Kubernetes the Job is kept once done, like the takeover's, and never runs again. Unlike the other four, nothing retries it once it's run: there's nothing left to retry it against (the app is already gone natively; the Job stays Complete on Kubernetes). A failure still shows (`nixlab_handover_failed`, `NixlabHandoverStuck`, the Kubernetes Job's own pod retries up to its `backoffLimit`) and never blocks the rest of the handover, since the data still moves. So it must still be idempotent, same as the rest.

**Where it runs.** Natively, as root, in the handover's own unit (`nixlab-handover-<app>`, `nixlab-handover-retire-<app>`, `nixlab-handover-running-<app>`; `takeover.after` in `nixlab-handover-after-<app>`), with `bash`, coreutils, restic and `hooks.packages = pkgs: [ ... ]` on `PATH` (the app's own commands are at their full path, e.g. `/run/current-system/sw/bin/nextcloud-occ`). On Kubernetes, as root, in a container of its own (`nixlab-hook-<hook>`: `nixlab-hook-retire-before`, ...) in the handover's Jobs, with the volumes at `/nixlab-handover/<claim>` (the `VOLUME_*` paths, `retire.running` excepted), the `nixlab-handover` Secret's keys (S3, restic's password) and `hooks.envFrom`'s (e.g. `[ { secretRef.name = "<app>-db"; } ]`, a database's password; `secretRef.optional = true` for one that's there only on some switches) in its environment. The image is `hooks.image`, else VolSync's (a shell and restic, little more): give your own for your tools (with `/bin/sh` and coreutils).

**A hook must be idempotent: running it twice does no harm.** That's because a failing hook fails the switch the same way a failing restore does: the step is tried again (natively by systemd; on Kubernetes the Job retries the pod; `retire.running` excepted, above), `NixlabHandoverStuck` fires (or, for a `takeover.before` on Kubernetes, `NixlabHandoverConflict`), and a failing `retire.before` or `takeover.before` hook keeps the app from starting on the new side until it succeeds, because the data isn't handed over, or not taken over, yet. `retire.after` and `takeover.after` run once the data has moved, so theirs alert and are retried without holding the app.

A hook that hasn't succeeded stays pending: a `.nixlab-hook-<hook>` file in each volume, removed once it has run. It runs again on the next try, the same way `retire.before` does while the data isn't handed over yet.

```nix
# catalog/handover/<name>.nix (or a nixlab.app's handover): the app's
# own repair after it lands on either side, a marker for its own logs.
{ lib, ... }:
{
  hooks = {
    takeover.before = ''
      echo "$FROM -> $TO ($HANDOVER_ID)" >> "$VOLUME_DATA/.switched"
    '';
    takeover.after = {
      native = "/run/current-system/sw/bin/myapp-ctl repair";
      kubernetes = "myapp-ctl --data $VOLUME_DATA repair";
    };
    image = "docker.io/example/myapp-tools:1.2.3";
  };
}
```

Names it doesn't know (`hooks.retire.beforee`, a `convert.toKubernets`) are refused, with the ones it has.
