# The `nix run .#<name>` helpers. Their logic is Nix (what to generate, IP
# allocation, templates); each becomes a small script for the parts Nix can't
# do itself: prompting, creating keys, calling sops, writing files.
#
# mode "consumer": a homelab repo made from template/ (vars.nix, secrets.yaml,
#   secrets/k8s/, apps/ at its root): init, add-wg-user, new-app, install,
#   render, update, secrets.
# mode "library": the nixlab repository itself: update (platform image
#   digests and the VM tests' images too), fix, new (skeletons).
# paths: where a homelab repo keeps vars.nix, secrets.yaml and hosts/, relative
#   to its root (a repo that uses mkNixlab directly can lay them out its own way).
# installerImage: what `reinstall` boots (tests pass a stub; the real one is
#   tools/install/installer-image.nix).
# secretsData: the config's Kubernetes Secrets ({ declared; values; } from the
#   render), built into `secrets`/`init` so they work offline.
{
  pkgs,
  nixidyCli,
  vars,
  mode ? "consumer",
  paths ? { },
  installerImage ? null,
  secretsData ? null,
  appsData ? null,
  # Your catalog entries (mkFlake's extraCatalog), over nixlab's.
  extraCatalog ? null,
  # The lab's catalog, evaluated once by mkNixlab (its catalogApps; mkFlake
  # passes it). Without it, the tools that need it evaluate it themselves.
  catalogApps ? null,
}:

let
  inherit (pkgs) lib;
  library = mode == "library";
  p = {
    vars = "vars.nix";
    secrets = "secrets.yaml";
    hosts = "hosts";
  }
  // paths;

  # A tool, run from anywhere in the repository: it starts at the root (the
  # first directory up with flake.nix and vars.nix). Shellchecked at build
  # time. NIXLAB_CALLER_DIR: where you ran it (a file a tool saves for you
  # lands there).
  mkTool =
    {
      name,
      runtimeInputs ? [ ],
      text,
    }:
    pkgs.writeShellApplication {
      name = "nixlab-${name}";
      inherit runtimeInputs;
      text = ''
        export NIXLAB_CALLER_DIR=''${NIXLAB_CALLER_DIR:-$PWD}
      ''
      + (
        if library then
          ''
            until [[ -f flake.nix && -d template && -d modules ]]; do
              [[ $PWD != / ]] || { echo "Run this inside the nixlab repository." >&2; exit 1; }
              cd ..
            done
          ''
        else
          ''
            until [[ -f flake.nix && -f ${p.vars} ]]; do
              [[ $PWD != / ]] || { echo "Run this inside your homelab repository (where ${p.vars} is)." >&2; exit 1; }
              cd ..
            done
          ''
      )
      + text;
    };
  # save "<message>" <path>...: what a command changed, committed and pushed
  # for you. Exactly these paths (nothing else you staged), as you (your git
  # identity, or nixlab's if git has none yet), pushed to the branch's
  # upstream (or the remote's branch of the same name). No remote, or the
  # push fails: it says so and how to push, and the commit stays.
  # no_commit=1 (a command's --no-commit): neither; it says what to commit.
  # Returns non-zero only when the commit itself fails (a hook refused it).
  # save_check <path>...: before a command changes them; a path that already
  # has changes of yours (uncommitted, staged or not) is left out of the
  # commit, with a word on it: your changes are yours to commit.
  saveHelpers = ''
    no_commit=''${no_commit:-0}
    save_dirty=()
    save_check() {
      local p
      git rev-parse --git-dir >/dev/null 2>&1 || return 0
      for p in "$@"; do
        if ! git diff --quiet -- "$p" 2>/dev/null \
          || { git rev-parse -q --verify HEAD >/dev/null && ! git diff --cached --quiet -- "$p" 2>/dev/null; }; then
          save_dirty+=("$p")
        fi
      done
    }
    save() {
      local msg=$1 p d up remote branch err mine
      shift
      local paths=() id=()
      for p in "$@"; do
        mine=0
        for d in "''${save_dirty[@]}"; do [[ $d != "$p" ]] || mine=1; done
        if [[ $mine == 1 ]]; then
          echo "$p had changes of yours before this, so it isn't committed: review and commit it yourself (git diff HEAD $p)."
          continue
        fi
        if [[ -e $p ]] || git ls-files --error-unmatch -- "$p" >/dev/null 2>&1; then paths+=("$p"); fi
      done
      [[ ''${#paths[@]} -gt 0 ]] || return 0
      if [[ $no_commit == 1 ]]; then
        echo "Not committed (--no-commit): review, then commit and push ''${paths[*]}."
        return 0
      fi
      if ! git rev-parse --git-dir >/dev/null 2>&1; then
        echo "Not committed: this isn't a git repository (git init, then commit ''${paths[*]})."
        return 0
      fi
      git add -A -- "''${paths[@]}"
      git diff --cached --quiet -- "''${paths[@]}" && return 0
      git config user.email >/dev/null || id=(-c user.name=nixlab -c user.email=nixlab@localhost)
      if ! err=$(git "''${id[@]}" commit -q -m "$msg" -- "''${paths[@]}" 2>&1); then
        echo "Couldn't commit ''${paths[*]}:" >&2
        printf '  %s\n' "$err" >&2
        echo "The changes are staged: fix that, then git commit && git push." >&2
        return 1
      fi
      echo "Committed: $msg (''${paths[*]})."
      if up=$(git rev-parse --abbrev-ref --symbolic-full-name '@{u}' 2>/dev/null); then
        if err=$(git push -q 2>&1); then echo "Pushed to $up."
        else
          echo "Couldn't push to $up: ''${err##*$'\n'}"
          echo "The commit is kept: push it yourself later (git push)."
        fi
      elif remote=$(git remote | grep -x origin || git remote | head -n 1) && [[ -n $remote ]] \
        && branch=$(git symbolic-ref --short -q HEAD); then
        if err=$(git push -q -u "$remote" "$branch" 2>&1); then echo "Pushed to $remote/$branch."
        else
          echo "Couldn't push to $remote/$branch: ''${err##*$'\n'}"
          echo "The commit is kept: push it yourself later (git push -u $remote $branch)."
        fi
      else
        echo "Not pushed: this repository has no remote yet. The commit is kept; to put it on GitHub:"
        echo "  gh repo create <owner>/<name> --source . --push   (or: git remote add origin <url> && git push -u origin HEAD)"
      fi
    }
  '';
  # The shared library (lib/): nixlab.nodes, ... for every tool. lib/ no
  # longer reaches into modules/ itself (tests/unit/repo.nix
  # no-cross-imports); tools/ is free to, so it builds these itself.
  nixlab = import ../lib {
    inherit lib;
    handover = import ../modules/apps/handover {
      inherit lib;
      names = import ../lib/helpers/names.nix { inherit lib; };
    };
    interfaces = import ../modules/interfaces.nix {
      inherit lib;
      core = import ../modules/core { inherit lib; };
    };
  };
  args = {
    inherit
      pkgs
      lib
      vars
      mkTool
      saveHelpers
      library
      secretsData
      appsData
      nixlab
      extraCatalog
      catalogApps
      ;
    # Reaching the nodes and the cluster (tools/nodes/cluster.nix): shared by
    # backup, restore, logs, ca and status, built once here so none of them
    # import it across tools/'s area directories.
    cluster = import ./nodes/cluster.nix {
      inherit lib nixlab vars;
      inherit (args) sshHelpers;
    };
    # What a node's sops.secrets entry for secrets.yaml looks like
    # (tools/nodes/node-secrets.nix), for `nixlab secrets`.
    nodeSecrets = import ./nodes/node-secrets.nix { inherit lib vars; };
    secretsPath = p.secrets;
    hostsDir = p.hosts;
    varsPath = p.vars;
    # Bash, for every command a tool runs on a node over SSH: remote_line
    # <command> is the line to hand ssh for it. ssh gives that line to the
    # node user's login shell, which needn't be bash (fish parses neither
    # if/then/fi nor VAR=x cmd): the line is the command as base64 (nothing
    # any shell interprets), in single quotes, decoded and run by bash
    # itself. stdin, stdout, stderr and the exit status are the command's.
    # (sshHelpers has it; a tool with its own ssh calls takes it alone.)
    remoteShell = ''
      # shellcheck disable=SC2329 # not every tool reaches a node
      remote_line() { printf "bash -c 'eval \"\$(printf %%s %s | base64 -d)\"'" "$(printf %s "$1" | base64 | tr -d '\n')"; }
    '';
    # For the tools that reach the nodes: on <address> <command> runs it
    # there as you, under bash (remote_line; $user; NIXLAB_SSH: the tests'
    # stand-in; $sshTimeout, if set, how long to wait for the connection;
    # $SSH "''${ssh_opts[@]}" for ssh's own options), kube <master>
    # <arguments> runs kubectl there.
    sshHelpers = ''
      ${args.remoteShell}
      SSH=''${NIXLAB_SSH:-ssh}
      user=${lib.escapeShellArg vars.username}
      ssh_opts=(-o BatchMode=yes -o ConnectTimeout="''${sshTimeout:-10}")
      on() { $SSH "''${ssh_opts[@]}" "$user@$1" "$(remote_line "$2")"; }
      # shellcheck disable=SC2329 # not every tool runs kubectl
      kube() { on "$1" "KUBECONFIG=/etc/rancher/k3s/k3s.yaml kubectl $2"; }
    '';
    # After sshHelpers, for the tools that reach the nodes: awake <node>...
    # (by its name in vars.nix, hostname or address) wakes each node with
    # wakeOnLan that doesn't answer over SSH, and waits until it does
    # (NIXLAB_WAKE_TIMEOUT seconds, 300 by default), saying so; non-zero if
    # one didn't come up. A node without wakeOnLan: nothing, not even SSH.
    # wake_send <mac>: one magic packet (NIXLAB_WAKEONLAN: the tests'
    # stand-in for wakeonlan).
    wakeHelpers =
      let
        wakeable = lib.filterAttrs (_: n: n ? wakeOnLan) vars.nodes;
        addressOf = nixlab.nodes.sshAddress;
        # [<name|hostname|address>]=<value>, for each wakeable node.
        cases =
          f:
          lib.concatStrings (
            lib.mapAttrsToList (
              name: n:
              lib.concatMapStrings (k: " [${lib.escapeShellArg k}]=${lib.escapeShellArg (f n)}") (
                lib.unique [
                  name
                  n.hostname
                  (addressOf n)
                ]
              )
            ) wakeable
          );
      in
      ''
        WAKEONLAN=''${NIXLAB_WAKEONLAN:-${pkgs.wakeonlan}/bin/wakeonlan}
        declare -A wol_mac=(${cases (n: n.wakeOnLan.mac)} )
        declare -A wol_addr=(${cases addressOf} )
        declare -A wol_name=(${cases (n: n.hostname)} )
        # (Not every tool uses both.)
        # shellcheck disable=SC2329
        wake_send() { "$WAKEONLAN" "$1" >/dev/null; }
        # shellcheck disable=SC2329,SC2120
        awake() {
          local a addr waiting=() deadline rc=0
          for a in "$@"; do
            [[ -n "''${wol_mac[$a]:-}" ]] || continue
            addr=''${wol_addr[$a]}
            if on "$addr" true 2>/dev/null; then continue; fi
            echo "waking ''${wol_name[$a]}: it doesn't answer over SSH at $addr (Wake-on-LAN to ''${wol_mac[$a]})..." >&2
            wake_send "''${wol_mac[$a]}" || { echo "couldn't send the wake-up to ''${wol_name[$a]}" >&2; rc=1; continue; }
            waiting+=("$addr")
          done
          deadline=$((SECONDS + ''${NIXLAB_WAKE_TIMEOUT:-300}))
          for addr in "''${waiting[@]}"; do
            until on "$addr" true 2>/dev/null; do
              if ((SECONDS >= deadline)); then
                echo "''${wol_name[$addr]} didn't wake up within ''${NIXLAB_WAKE_TIMEOUT:-300}s (its BIOS's Wake-on-LAN setting, its power?)." >&2
                rc=1
                continue 2
              fi
              sleep "''${NIXLAB_WAKE_INTERVAL:-5}"
            done
            echo "''${wol_name[$addr]} is awake." >&2
          done
          return "$rc"
        }
      '';
  };

  # nix run .#fix (nixlab fix): the update tool's fix (tools/ops/update.sh), on
  # its own: everything that follows from the pins, written again.
  mkFix =
    update:
    mkTool {
      name = "fix";
      runtimeInputs = [ update ];
      text = ''exec nixlab-update fix "$@"'';
    };

  # `nixlab help`, and the docs' CLI reference (docs/cli.md).
  cliCommands =
    tools:
    map (c: c // { package = tools.${c.name}; }) [
      {
        name = "start";
        usage = "nixlab start";
        about = "Set up your first lab, step by step";
        details = "Asks only what it can't find out, finds your machine on the network (booted from nixlab's installer), pairs with it using the code on its screen, installs it, and ends with your apps' addresses and the router settings to make. One machine for now; grow it into a cluster later with grow.";
      }
      {
        name = "init";
        usage = "nixlab init";
        about = "Repair a repository's keys and secrets";
        details = "Creates what's missing (your age key, the cluster SSH key, secrets.yaml, the cluster's Secrets) and leaves the rest alone. nixlab start runs it for you, and nixlab doctor --fix when something is missing.";
        hidden = true;
      }
      {
        name = "doctor";
        usage = "nixlab doctor [--fix] [--no-commit]";
        about = "Check your repository and the machines";
        details = "Before or after installing; says how to fix each problem, and changes nothing. --fix: makes the fixes it knows itself (the leak guard, missing keys and secrets, generated Secrets, settings a release renamed), says what it changed, and commits and pushes it (--no-commit: not).";
      }
      {
        name = "install";
        usage = "nixlab install <node> <target> [--yes] [--dry-run] [--no-commit]";
        about = "Install a node over SSH, erasing its disk";
        details = "target: how to reach it, e.g. root@192.168.1.20. Other options go to nixos-anywhere. A hardware config it reads off the machine (hosts/<hostname>/) is committed and pushed; --no-commit: not.";
      }
      {
        name = "add-node";
        usage = "nixlab add-node <name> <root@IP> [--master] [--disk /dev/sda] [--address IP] [--yes] [--dry-run] [--no-commit]";
        about = "Add a machine: its entry in vars.nix, then the install";
        details = "It joins the cluster when it boots. The machine: any Linux with SSH. Once installed, its entry and hardware config are committed and pushed; --no-commit: not.";
      }
      {
        name = "grow";
        usage = "nixlab grow <name> <root@IP> [--master] [--disk /dev/sda] [--address IP] [--yes] [--dry-run] [--no-commit]";
        about = "Turn one machine into a cluster, without reinstalling it";
        details = "For profile = \"single\": sets profile = \"cluster\" and Kubernetes on in vars.nix, commits and pushes it, then adds the new machine (add-node). At its next upgrade your machine becomes the first master, keeping its data, and each app that moves onto Kubernetes takes its data along through its per-app backups. Refuses, changing nothing, when an app would move without per-app backups to S3, or a service has no address of its own yet (metallbPool, gateway.address, dns.address, vpn.address). --dry-run: the plan.";
      }
      {
        name = "replace-node";
        usage = "nixlab replace-node <old> <new> <root@IP> [--disk /dev/sda] [--no-wait] [--yes] [--dry-run] [--no-commit]";
        about = "Put a new machine in place of a node (e.g. a dead one)";
        details = "Drains the old node, gives the new one its role in vars.nix, installs it, commits and pushes the change (--no-commit: not), then forgets the old node and its Longhorn disk.";
      }
      {
        name = "remove-node";
        usage = "nixlab remove-node <node>... [--poweroff] [--yes] [--dry-run] [--no-commit]";
        about = "Take a machine out of the lab";
        details = "Cordons and drains it (with Longhorn, its replicas move to the other nodes first and the volumes are healthy before it goes), deletes it from the cluster (masters one at a time, each checked out of etcd, etcdctl member remove if need be, the API healthy before the next), removes its entry from vars.nix and hosts/<hostname>/, and commits and pushes that (--no-commit: not). Refuses the last master, and an even number of masters left at the end. Asks you to type its name; --yes doesn't. --poweroff: powers it off over SSH.";
      }
      {
        name = "promote";
        usage = "nixlab promote <worker>... [--yes] [--dry-run]";
        about = "Turn workers into masters";
        details = "Sets master = true in vars.nix (and clusterInit on the master the cluster grew from), commits and pushes it, upgrades the masters, then each worker in turn: drained, deleted from the cluster, upgraded (nixlab upgrade) and waited for until it's a Ready control-plane node, its Longhorn volumes healthy again. Masters come in odd numbers: from one master, promote two workers at once.";
      }
      {
        name = "discover";
        usage = "nixlab discover [--json]";
        about = "Find machines running nixlab's installer on your network";
        details = "They announce themselves (mDNS) once booted from the installer's USB stick or nixlab netboot.";
      }
      {
        name = "pair";
        usage = "nixlab pair <address> [--key ~/.ssh/nixlab-cluster] [--json]";
        about = "Give a machine running the installer your key, with the code on its screen";
        details = "Then shows its hardware and the disk it would install on (the largest internal one).";
      }
      {
        name = "netboot";
        usage = "nixlab netboot";
        about = "Serve the installer over the network (PXE)";
        details = "Install new machines without a USB stick: they come up as nixlab-installer. Needs sudo; Ctrl-C stops it.";
      }
      {
        name = "reinstall";
        usage = "nixlab reinstall <node> [--yes] [--dry-run] [--new-cluster]";
        about = "Reinstall a running node from scratch, remotely";
        details = "--new-cluster: the only master. It backs every app up, reinstalls, lets the workers join the new cluster and restores every app.";
      }
      {
        name = "unlock";
        usage = "nixlab unlock <node> [--dry-run]";
        about = "Unlock an encrypted node waiting for its passphrase";
        details = "Gives its boot stage the passphrase from secrets.yaml, waits for it to boot, and enrolls its TPM again.";
      }
      {
        name = "wake";
        usage = "nixlab wake <node>... | --all";
        about = "Wake nodes with Wake-on-LAN";
        details = "Needs nodes.<name>.wakeOnLan in vars.nix. status, upgrade, logs, remove-node and promote wake such a node themselves when it doesn't answer.";
      }
      {
        name = "upgrade";
        usage = "nixlab upgrade [<node>] [--force] [--dry-run]";
        about = "Run the nightly upgrade now";
        details = "Each node builds main of your repository and switches, one at a time, masters first. Push your changes first. With continuous deploys, comin is asked to fetch main now, and waited for until it has deployed it; with autoUpgrade off, the node switches to main without a reboot. --force: upgrade even when the rollout is held (a node before it failed).";
      }
      {
        name = "status";
        usage = "nixlab status [--offline [--json]]";
        about = "The whole lab on one screen";
        details = "Every node, the apps, certificates, backups and Longhorn's volumes, over SSH (a node with wakeOnLan that sleeps is woken first). Read-only. --offline (or --routes): from your repository, without SSH, every app's address, who reaches it, where it runs, its volumes and whether they're backed up, and each app namespace's isolation; --json for scripts.";
      }
      {
        name = "backup";
        usage = "nixlab backup <app> | --all";
        about = "Back an app up now";
        details = "Wherever it runs (per-app backups): on Kubernetes each of its volumes, natively its backup on its node (the app stops while it's copied). Waits until done.";
      }
      {
        name = "restore";
        usage = "nixlab restore [--as-of <time>] [--db] <app> | --db <namespace>/<db> | --storage-class <class> <app|namespace/claim> | --all --as-of <time>";
        about = "Restore an app from its backups";
        details = "Its current data is replaced; it's stopped meanwhile and started again. --as-of: the last backup before then (e.g. 2026-12-01T03:00:00Z). --db: back to its database dump (apps that keep one, e.g. Nextcloud, with the app's own repair after it; or a nixlab.database: --db <namespace>/<name>). --storage-class: move an app's volumes to another storage class (after storage.enable changed; the VolumeStorageClassChanged alert says which), as they are now. --all --as-of: every app, after a new cluster. Asks first; --yes doesn't.";
      }
      {
        name = "import";
        usage = "nixlab import data <app> <source> [--image <name>] [--db-dump <file>] [--restic-repo <repo>] [--restic-snapshot <id>] [--apply] [--force]";
        about = "Bring an app's existing data in";
        details = "source: a folder (local, or user@host:/path over SSH), a Docker named volume (docker:<volume>[@host]), an archive (.tar, .tar.gz, .tar.zst, .zip; local or over SSH) or restic (with --restic-repo and --restic-snapshot). --image: which of the app's recognized images it's laid out like (default: its own pinned image, or, with more than one, whichever one's paths are the only ones found there). --db-dump: its database's dump, for an app whose database is a server (see its catalog page for the exact format). Natively: stopped, each volume replaced and given back its owner, then started. On Kubernetes: scaled to 0, each volume's claim filled through a short-lived helper pod, then scaled back up. Dry run by default (prints each volume's source, target, size and owner, and the database and after steps); --apply does it. --force: past a warned major version downgrade.";
      }
      {
        name = "logs";
        usage = "nixlab logs [-f] [--since <time>] <app|node> [unit]";
        about = "An app's or a node's logs";
        details = "An app wherever it runs: on Kubernetes, all its containers (from the first master that answers); natively, its service's journal on its node. A node: its errors since boot, or one unit's journal (e.g. nixos-upgrade). -f follows, --since 1h starts there; otherwise the last 200 lines.";
      }
      {
        name = "ca";
        usage = "nixlab ca [--out <file>]";
        about = "Your lab's CA certificate, to trust on your devices";
        details = "Without Cloudflare the lab's HTTPS certificates come from its own CA: this fetches its public certificate over SSH (never a key) and prints it, or saves it with --out, with its SHA-256 fingerprint. https://ca.<domain> serves the same, with how to trust it.";
      }
      {
        name = "new-app";
        usage = "nixlab new-app <name> <image> <port> [--no-commit]";
        about = "Add an app (apps/<name>.nix)";
        details = "Writes apps/<name>.nix with the image pinned by digest, then commits and pushes it (in a terminal it asks first; --no-commit: not): Argo CD deploys it.";
      }
      {
        name = "new";
        usage = "nixlab new app <name> <image> <port> [--no-commit]";
        about = "Start something from a skeleton";
        details = "app: the same as nixlab new-app. In nixlab's own repository, nix run .#new -- catalog-app <name> and platform-service <name> start a catalog app and a platform service.";
        hidden = true;
      }
      {
        name = "routes";
        usage = "nixlab routes [--json]";
        about = "The same as nixlab status --offline";
        details = "Kept so scripts keep working.";
        hidden = true;
      }
      {
        name = "add-wg-user";
        usage = "nixlab add-wg-user <name> [--group <group>] [--ip <address>] [--no-commit] | --show <name> | --remove <name> [--no-commit]";
        about = "Add a VPN user and print their WireGuard config";
        details = "Adds them to vars.nix (group: family unless you say; the next free address), stores their keys, commits and pushes, and prints their WireGuard config with a QR code to scan, saving it as ./<name>.conf. --show: the config and QR code again. --remove: takes them out of vars.nix and their keys out of the secrets.";
      }
      {
        name = "secrets";
        usage = "nixlab secrets list | sync [--yes | --generated-only] [--no-commit] [--apply] | set <value> [--generate] [--force] [--no-commit] [--apply] | get <value>";
        about = "Every password and key: the cluster's Secrets (secrets/k8s/) and the nodes' (secrets.yaml)";
        details = "list: every value, where it comes from, set or missing (never a value). sync: create what's missing, asking only for values from elsewhere (--generated-only: only the cluster's generated values, no key needed, as the render workflow does on every push). set/get: one value, in every Secret that carries it, or one of the nodes' (the ones your nodes' config declares). A change to the nodes' secrets is committed and pushed (--no-commit: not); they get it at their next upgrade, or now with --apply.";
      }
      {
        name = "rekey";
        usage = "nixlab rekey [--finish] [--dry-run] [--no-commit]";
        about = "Replace the age key that encrypts secrets.yaml";
        details = "First a new key joins the old one everywhere, secrets.yaml is encrypted for it, and that is committed and pushed (--no-commit: not); then --finish removes the old key.";
      }
      {
        name = "render";
        usage = "nixlab render";
        about = "Render the Kubernetes manifests into ./result";
        details = "The same render CI pushes for Argo CD.";
      }
      {
        name = "update";
        usage = "nixlab update [list | apply <id>]";
        about = "Update inputs, charts and images";
        details = "One change at a time, each checked; what the weekly CI job runs. One update per app: update:<kind>/<app> (its chart within the major version, its images' digests), version:<kind>/<app> (its images' newer tags, its releases), major:<kind>/<app> (new major versions); a pin no app owns gets its own (input:<name>, chart:<name>, image:<ref>, ...). list: the ones with an update; apply <id>: one of them.";
      }
      {
        name = "fix";
        usage = "nixlab fix";
        about = "Write again what follows from your pins, and format";
        details = "After you (or Renovate) changed pins/default.nix: pins/lock.json's hashes, flake.lock following the nixlab release in flake.nix, charts/ moved into pins/ (from before pins/), then nixfmt over every Nix file. The same as nix run .#fix; a check that's out of date says to run it.";
      }
    ];
in
if library then
  let
    update = import ./ops/update.nix args;
  in
  {
    inherit update;
    fix = mkFix update;
    # A catalog app or a platform service from a skeleton (tools/dev/new.nix).
    new = import ./dev/new.nix (args // { updateTool = update; });
    # The tests' Secrets (tests/vm/secrets/k8s/) are made with it too.
    secrets = import ./secrets/secrets.nix args;
    # What tests what (lib.testIndex), read from the outside: affected,
    # coverage (tools/dev/check.nix).
    check = import ./dev/check.nix args;
  }
else
  let
    install = import ./install/install.nix args;
    installerImage' =
      if installerImage != null then
        installerImage
      else
        import ./install/installer-image.nix { inherit pkgs lib vars; };
    tools = {
      init = import ./install/init.nix (args // { secretsTool = tools.secrets; });
      new-app = import ./dev/new-app.nix args;
      new = import ./dev/new.nix (
        args
        // {
          updateTool = tools.update;
          newAppTool = tools.new-app;
        }
      );
      add-wg-user = import ./secrets/add-wg-user.nix (
        args
        // {
          secretsTool = tools.secrets;
          initTool = tools.init;
        }
      );
      inherit install;
      reinstall = import ./nodes/reinstall.nix (
        args
        // {
          inherit install;
          installerImage = installerImage';
        }
      );
      update = import ./ops/update.nix args;
      fix = mkFix tools.update;
      wake = import ./nodes/wake.nix args;
      unlock = import ./nodes/unlock.nix args;
      rekey = import ./secrets/rekey.nix args;
      secrets = import ./secrets/secrets.nix (args // { upgradeTool = tools.upgrade; });
      status = import ./ops/status.nix args;
      logs = import ./ops/logs.nix args;
      ca = import ./secrets/ca.nix args;
      backup = import ./data/backup.nix args;
      restore = import ./data/restore.nix args;
      import = import ./data/import.nix args;
      upgrade = import ./ops/upgrade.nix args;
      routes = import ./ops/routes.nix args;
      doctor = import ./ops/doctor.nix (
        args
        // {
          initTool = tools.init;
          secretsTool = tools.secrets;
        }
      );
      add-node = import ./nodes/add-node.nix args;
      grow = import ./nodes/grow.nix args;
      replace-node = import ./nodes/replace-node.nix args;
      remove-node = import ./nodes/remove-node.nix args;
      promote = import ./nodes/promote.nix (args // { upgradeTool = tools.upgrade; });
      # The first lab, step by step (nixlab start), and what it's made of.
      discover = import ./nodes/discover.nix args;
      pair = import ./nodes/pair.nix args;
      start = import ./install/start.nix (
        args
        // {
          tools = {
            inherit (tools)
              init
              secrets
              discover
              pair
              ;
            addNode = tools.add-node;
          };
        }
      );
      netboot = import ./install/netboot.nix (args // { installerImage = installerImage'; });
      render = mkTool {
        name = "render";
        runtimeInputs = [ nixidyCli ];
        text = ''
          nixidy build .#homelab "$@"
          echo "Rendered manifests: ./result (one directory per app)"
        '';
      };
    };
  in
  tools
  // {
    # `nixlab <command>`: these tools behind one command (tools/cli.nix).
    nixlab = (import ./cli.nix { inherit pkgs; }).mkCli {
      where = "your homelab repository";
      commands = cliCommands tools;
    };
  }
