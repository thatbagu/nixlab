# nixlab upgrade [<node>] [--force] [--dry-run]: the nightly upgrade,
# now. Each node builds main of gitRepository and switches to it
# (modules/nixos/base/auto-upgrade: the nixos-upgrade unit, rebooting only if
# the kernel changed and reboots are allowed), one at a time, masters first;
# the next waits until the node is back and Ready (without Kubernetes: back
# over SSH, booted and done upgrading). Push your changes first: nodes build
# from git. With Kubernetes, each node's own gate also applies (it follows the
# nodes before it, and stops if one of them failed): --force skips it, and
# so does upgrading one node alone (it then builds main as it is). A node
# with wakeOnLan that doesn't answer is woken first. How a node upgrades
# is read from the node itself (what autoUpgrade deployed there): the
# nightly upgrade (its nixos-upgrade unit) is started; with continuous
# deploys, comin is asked to fetch main now and the tool waits until comin
# has deployed main's commit (never a second deployer beside it); with
# autoUpgrade off, the node builds main and switches with nixos-rebuild,
# without a reboot.
{
  pkgs,
  lib,
  nixlab,
  vars,
  mkTool,
  sshHelpers,
  wakeHelpers,
  ...
}:

let
  addressOf = nixlab.nodes.sshAddress;
  # Masters first (the control plane), then workers, by hostname.
  ordered = lib.sort (
    a: b:
    if (a.master or false) != (b.master or false) then (a.master or false) else a.hostname < b.hostname
  ) (lib.mapAttrsToList (key: n: n // { inherit key; }) vars.nodes);
  # What a node without the nightly upgrade switches to: main, as the
  # nightly upgrade builds it (the flake names each node's configuration
  # after its key in nodes).
  flakeOf = n: "git+${vars.gitRepository}?ref=main#${n.key}";
  masters = lib.filter (n: n.master or false) ordered;
  au = vars.autoUpgrade or { };
  # Continuous deploys: comin deploys a new commit staggerSeconds after the
  # node before it (modules/nixos/base/auto-upgrade), so a node's wait is
  # 20 minutes plus its turn (in polls of 10s).
  cominTries = position: 120 + (position * (au.staggerSeconds or 60) + 9) / 10;
  # (vars.nix as written: untyped.)
  withKubernetes = vars.kubernetes.enable;
  # What the next node waits for.
  readyWord = if withKubernetes then "Ready" else "back";
in
mkTool {
  name = "upgrade";
  runtimeInputs = with pkgs; [
    openssh
    coreutils
    git
  ];
  text = ''
    ${sshHelpers}
    ${wakeHelpers}
    only="" dry=0 force=0
    for a in "$@"; do
      case "$a" in
        --dry-run) dry=1 ;;
        --force) force=1 ;;
        -*) echo "usage: nixlab upgrade [<node>] [--force] [--dry-run]" >&2; exit 2 ;;
        *) only=$a ;;
      esac
    done
    [[ $dry == 0 ]] || echo "Dry run: nothing changes."
    ${
      if withKubernetes then
        ''
          # One node alone: it can't wait for the others (they aren't upgrading).
          if [[ -n "$only" && $force == 0 ]]; then
            force=1
            echo "Upgrading $only alone: it builds main as it is, without waiting for the nodes before it."
          fi
        ''
      else
        ''
          [[ $force == 0 ]] || echo "(--force: without Kubernetes there's no gate to skip.)"
        ''
    }
    ${
      if withKubernetes then
        ''
          masters=(${lib.concatMapStringsSep " " (n: lib.escapeShellArg (addressOf n)) masters})
          ready() { # hostname address: Ready, as any master sees it
            for m in "''${masters[@]}"; do
              r=$(kube "$m" "get node $1 -o jsonpath='{.status.conditions[?(@.type==\"Ready\")].status}'" 2>/dev/null) && { [ "$r" = True ]; return; }
            done
            return 1
          }
        ''
      else
        ''
          # No Kubernetes to ask: the node answers over SSH, has finished
          # booting and isn't upgrading any more.
          ready() { # hostname address
            # (Both exit non-zero for some states: their output tells.)
            r=$(on "$2" "systemctl is-active nixos-upgrade.service; systemctl is-system-running" 2>/dev/null || true)
            r=''${r//$'\n'/ }
            case $r in
              activating\ * | *\ starting | *\ initializing) return 1 ;;
              *\ running | *\ degraded) return 0 ;;
              *) return 1 ;;
            esac
          }
        ''
    }
    # main (read once) and poll: only for nodes that deploy continuously
    # (comin); a lab without one never reads them.
    # shellcheck disable=SC2034
    done_any=0 main=""
    # shellcheck disable=SC2034
    poll=''${NIXLAB_POLL:-10}
    ${lib.concatStrings (
      lib.imap0 (i: n: ''
        if [[ -z "$only" || "$only" == ${lib.escapeShellArg n.hostname} ]]; then
          done_any=1
          addr=${lib.escapeShellArg (addressOf n)}
          if [[ $dry == 1 ]]; then echo "Would upgrade ${n.hostname} ($addr), then wait for it to be ${readyWord}."
          else
            echo "==> ${n.hostname} ($addr)"
            # Asleep, with Wake-on-LAN: woken first.
            awake "$addr" || { echo "${n.hostname} didn't wake up: stopping here." >&2; exit 1; }
            # What autoUpgrade deployed on it: the nightly upgrade, comin
            # (continuous deploys), or neither (autoUpgrade off).
            mode=$(on "$addr" "if systemctl cat nixos-upgrade.service >/dev/null 2>&1; then echo nightly; elif systemctl cat comin.service >/dev/null 2>&1; then echo continuous; else echo off; fi" || true)
            case $mode in
              nightly)
                ${lib.optionalString withKubernetes ''
                  # Skips the node's gate (modules/nixos/base/auto-upgrade/gate.nix).
                  if [[ $force == 1 ]]; then on "$addr" "sudo mkdir -p /run/nixlab-upgrade && sudo touch /run/nixlab-upgrade/force"; fi
                ''}
                # Waits for the build and switch; a reboot drops the connection.
                on "$addr" "sudo systemctl start nixos-upgrade.service" || echo "    (connection dropped: rebooting?)"
                ;;
              continuous)
                # comin deploys main itself: a second deployer beside it would
                # leave its state (status, metrics, last good system) stale.
                # It's asked to fetch now, and its record of each deploy
                # (postDeploymentCommand: /var/lib/nixlab/deployed, "<commit>
                # done|failed") tells when main's commit is deployed.
                if [[ -z "$main" ]]; then
                  main=$(git ls-remote ${lib.escapeShellArg vars.gitRepository} refs/heads/main | cut -f1)
                  [[ -n "$main" ]] || { echo "Couldn't read main's commit from ${vars.gitRepository} (git ls-remote): stopping here." >&2; exit 1; }
                fi
                echo "    ${n.hostname} deploys continuously (comin): asking comin to fetch main (''${main:0:7}) now, and waiting until it has deployed it."
                on "$addr" "sudo comin fetch >/dev/null" || echo "    (comin fetch failed: comin still checks main by itself every ${
                  toString (au.pollSeconds or 60)
                }s)"
                # main may move meanwhile: comin then deploys the newer
                # commit, so main is read again on each poll and either counts.
                deployed=""
                for _ in $(seq ${toString (cominTries i)}); do
                  deployed=$(on "$addr" "cat /var/lib/nixlab/deployed 2>/dev/null" || true)
                  [[ "$deployed" != "$main done" && "$deployed" != "$main failed" ]] || break
                  now=$(git ls-remote ${lib.escapeShellArg vars.gitRepository} refs/heads/main | cut -f1) || now=""
                  if [[ -n "$now" && "$deployed" == "$now "* ]]; then main=$now; break; fi
                  sleep "$poll"
                done
                case $deployed in
                  "$main done") ;;
                  "$main failed") echo "${n.hostname}: comin couldn't deploy ''${main:0:7} and stays on its last good system (journalctl -u comin on it says why): stopping here." >&2; exit 1 ;;
                  *) echo "${n.hostname}: comin hasn't deployed ''${main:0:7} in time (it last deployed: ''${deployed:-nothing yet}). A commit that doesn't build never deploys: comin status and journalctl -u comin on it say why. Stopping here." >&2; exit 1 ;;
                esac
                ;;
              off)
                echo "    ${n.hostname} has no automatic upgrades (autoUpgrade.enable = false): it builds main and switches to it now, without a reboot (a new kernel waits for its next boot)."
                on "$addr" ${lib.escapeShellArg "sudo nixos-rebuild switch --refresh --flake ${lib.escapeShellArg (flakeOf n)}"} \
                  || { echo "${n.hostname} didn't switch (its output above says why): stopping here." >&2; exit 1; }
                ;;
              *) echo "${n.hostname}: couldn't tell over SSH how it upgrades: stopping here." >&2; exit 1 ;;
            esac
            for _ in $(seq 120); do ready ${lib.escapeShellArg n.hostname} "$addr" && break; sleep 10; done
            ready ${lib.escapeShellArg n.hostname} "$addr" || { echo "${n.hostname} isn't ${readyWord} after 20 minutes: stopping here (nixlab status)." >&2; exit 1; }
            case $mode in
              nightly) echo "    $(on "$addr" 'systemctl show nixos-upgrade -p Result --value') - ${readyWord}" ;;
              continuous) echo "    deployed ''${main:0:7} - ${readyWord}" ;;
              *) echo "    switched - ${readyWord}" ;;
            esac
            ${lib.optionalString withKubernetes ''
              # held or skipped: this node didn't upgrade (its journal says why).
              outcome=""
              [[ $mode != nightly ]] || outcome=$(on "$addr" "cat /run/nixlab-upgrade/outcome 2>/dev/null" || true)
              case $outcome in
                held | skipped) echo "    ${n.hostname} didn't upgrade ($outcome): journalctl -u nixos-upgrade on it says why; --force upgrades it anyway." >&2 ;;
              esac
            ''}
          fi
        fi
      '') ordered
    )}
    [[ $done_any == 1 ]] || { echo "No node called $only in vars.nix." >&2; exit 1; }
  '';
}
