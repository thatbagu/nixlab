# `sh nixlab.sh try` / `nix run .#try`: a whole lab, locally, no hardware,
# no GitHub, no disk wipe (docs: Try it). It:
# - copies demo/ (a lab made from the template, preset vars.nix: profile
#   "single", a couple of catalog apps, a throwaway age key and secrets
#   like tests/vm's) into a writable folder, so the tour's edits are real
#   edits to a real vars.nix;
# - serves that copy's own git repository to the VM's NAT network (git's
#   smart HTTP, like tests/vm/git-http.py), standing in for GitHub: GitOps
#   reads the rendered branch from it, and `nix run .#upgrade` the main
#   branch, exactly as a real lab reads them from yours;
# - runs a local MinIO (tests/vm/s3.nix's own setup, as a plain process
#   instead of a NixOS service) for the per-app backups the runtime switch
#   carries data through;
# - boots the master as a QEMU VM (tools/install/local-vm.nix, unmodified:
#   this is that same `nix run .#vm`, on the copy);
# - then runs the tour (tools/try/tour.py): chapter 2 reboots that VM for
#   real, over this same ssh connection (wait_for_ssh, below).
{
  lib,
  pkgs,
  self, # nixlab's own source (this flake's), so the copy's flake.nix
  # doesn't re-download it: template/flake.nix instead points yours at a
  # release tag.
}:

let
  demoSrc = ../../demo;
  demoVars = import (demoSrc + "/vars.nix");
  inherit (demoVars) domain;
  # The declared hostname (vars.nix), like local-vm.nix's own master lookup:
  # chapter 2 checks the machine comes back as this, not a hand-edited one.
  masterNodeName = lib.findFirst (n: demoVars.nodes.${n}.master or false) null (
    lib.attrNames demoVars.nodes
  );
  masterHostname = demoVars.nodes.${masterNodeName}.hostname;
  gitHttp = ../../tests/vm/git-http.py;
  tour = ../try/tour.py;
  runtimeInputs = with pkgs; [
    bash
    git
    python3
    minio
    minio-client
    openssh
    curl
    gnused
    coreutils
    gnugrep
  ];
in
pkgs.writeShellApplication {
  name = "nixlab-try";
  inherit runtimeInputs;
  text = ''
    kvm_check() {
      [ "$(uname -s)" = Linux ] || return 0
      if [ ! -e /dev/kvm ]; then
        echo "nixlab try: no /dev/kvm here. It needs KVM for a VM fast enough to try (nested virtualization, on if this itself is a VM)." >&2
        echo "  Not available at all: the downloadable demo image (no KVM needed) is planned, not shipped yet." >&2
        exit 1
      fi
      if [ ! -r /dev/kvm ] || [ ! -w /dev/kvm ]; then
        echo "nixlab try: /dev/kvm is there but you can't use it. Add yourself to its group and log in again:" >&2
        echo "  sudo usermod -aG kvm \"\$(whoami)\"" >&2
        exit 1
      fi
    }
    kvm_check

    work=''${NIXLAB_TRY_DIR:-$PWD/nixlab-try}
    lab="$work/lab"
    mkdir -p "$work"

    if [ ! -d "$lab" ]; then
      mkdir -p "$lab"
      cp -R "${demoSrc}/." "$lab/"
      chmod -R u+w "$lab"
      sed -i "s#NIXLAB_TRY_SELF_PATH#path:${self}#" "$lab/flake.nix"
      git -C "$lab" init -q
      git -C "$lab" -c user.email=demo@${domain} -c user.name=nixlab add -A
      git -C "$lab" -c user.email=demo@${domain} -c user.name=nixlab commit -q -m "the demo lab (sh nixlab.sh new makes the same, from the template)"
      echo "nixlab try: your copy of the demo lab is at $lab -- the tour tells you when to edit vars.nix there."
    fi

    # --- the local git repository: GitOps' rendered branch, and main for
    # `nix run .#upgrade` -- instead of GitHub. render_and_push: what a real
    # lab's CI (the render) and `nixlab upgrade` (the pull) do, run here by
    # hand since there's no CI for a demo; the tour's chapters reuse it.
    git_dir="$work/git/rendered.git"
    render_and_push() {
      ( cd "$lab" && nix --extra-experimental-features "nix-command flakes" run .#render )
      ( cd "$lab" && git add -A && git -c user.email=demo@${domain} -c user.name=nixlab commit -q -m "$1" --allow-empty && git push -q "$git_dir" HEAD:main )
      rm -rf "$work/render-stage"
      cp -rL "$lab/result/." "$work/render-stage"
      ( cd "$work/render-stage" && git init -q -b k8s-rendered && git add -A \
          && git -c user.email=demo@${domain} -c user.name=nixlab commit -q -m "$1" \
          && git push -q "$git_dir" k8s-rendered --force )
    }
    if [ ! -d "$git_dir" ]; then
      git init -q --bare "$git_dir"
      git -C "$lab" push -q "$git_dir" HEAD:main
      render_and_push "the lab's starting point"
    fi
    git_pid="$work/git-http.pid"
    if ! { [ -s "$git_pid" ] && kill -0 "$(cat "$git_pid")" 2>/dev/null; }; then
      python3 ${gitHttp} "$work/git" 8000 >"$work/git-http.log" 2>&1 &
      echo $! >"$git_pid"
    fi

    # --- the local S3 (per-app backups): MinIO, like tests/vm/s3.nix, run
    # as a plain process instead of a NixOS service -----------------------
    s3_data="$work/s3-data"
    mkdir -p "$s3_data"
    s3_pid="$work/minio.pid"
    if ! { [ -s "$s3_pid" ] && kill -0 "$(cat "$s3_pid")" 2>/dev/null; }; then
      MINIO_ROOT_USER=minio-admin MINIO_ROOT_PASSWORD=minio-admin-secret \
        minio server --address 0.0.0.0:9000 --console-address 127.0.0.1:9001 "$s3_data" >"$work/minio.log" 2>&1 &
      echo $! >"$s3_pid"
      for _ in $(seq 30); do
        mc --config-dir "$work/mc" alias set root http://127.0.0.1:9000 minio-admin minio-admin-secret >/dev/null 2>&1 && break
        sleep 1
      done
      mc --config-dir "$work/mc" mb --ignore-existing root/homelab-backup >/dev/null
    fi

    cleanup() {
      [ -s "$git_pid" ] && kill "$(cat "$git_pid")" 2>/dev/null || true
      [ -s "$s3_pid" ] && kill "$(cat "$s3_pid")" 2>/dev/null || true
      [ -s "$work/vm.pid" ] && kill "$(cat "$work/vm.pid")" 2>/dev/null || true
    }
    trap cleanup EXIT INT TERM

    # --- the VM: that lab's own `nix run .#vm` (tools/install/local-vm.nix,
    # unmodified), backgrounded so the tour can run alongside it. Its age
    # key: the demo's own throwaway one (copied into the lab above), never
    # your real one (SOPS_AGE_KEY_FILE otherwise defaults to it) ----------
    echo "nixlab try: starting the lab's VM (its console: tail -f $work/vm.log; stopping this also stops the VM)."
    (
      cd "$lab"
      export SOPS_AGE_KEY_FILE="$lab/age-key.txt"
      exec nix --extra-experimental-features "nix-command flakes" run .#vm
    ) >"$work/vm.log" 2>&1 &
    echo $! >"$work/vm.pid"

    ssh_opts=(-p 2222 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=5)
    echo "nixlab try: waiting for it to boot (a couple of minutes, the first time)..."
    for _ in $(seq 180); do
      ssh "''${ssh_opts[@]}" demo@localhost true 2>/dev/null && break
      sleep 2
    done

    echo
    echo "Up. On your machine (add these to /etc/hosts, pointed at 127.0.0.1, to open them in a browser):"
    echo "  127.0.0.1  uptime-kuma.${domain} vaultwarden.${domain}"
    echo "https://uptime-kuma.${domain}:8443/ is already running (curl -k, or trust its CA first: docs/services.md)."
    echo

    # --- the tour: same engine, same chapters, as the CI test runs scripted.
    # Its chapters run in a fresh bash (tools/try/tour.py): work/lab/git_dir
    # and these functions (render_and_push, above) are exported so that
    # shell has them too.
    ssh_run() { ssh -p 2222 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=20 demo@localhost "$1"; }
    curl_check() { curl -fsk --resolve "$1:8443:127.0.0.1" "https://$1:8443$2" >/dev/null; }
    # Argo CD polls on its own schedule; nudge it right after a push
    # instead of waiting out that schedule.
    refresh_argocd() {
      ssh_run 'export KUBECONFIG=/etc/rancher/k3s/k3s.yaml; kubectl -n argocd get applications -o name | xargs -r -I{} kubectl -n argocd annotate {} argocd.argoproj.io/refresh=hard --overwrite'
    }
    # Chapter 2's reboot: a real `reboot` over this same ssh connection, from
    # the host (not from inside the VM, which couldn't wait for itself to
    # come back) -- then poll until a fresh ssh connection succeeds again,
    # the same way the VM's first boot is waited for above.
    wait_for_ssh() {
      for _ in $(seq 180); do
        ssh -p 2222 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=5 demo@localhost true 2>/dev/null && return 0
        sleep 2
      done
      return 1
    }
    # Chapter 5's typo, added to and removed from the real vars.nix (not
    # faked): uptime-kuma.enable's own line is there from the start, never
    # touched by an earlier chapter's edit, so inserting after it doesn't
    # depend on exactly how chapter 1 or 3's hand edit was typed.
    typo_add() {
      sed -i '/uptime-kuma\.enable = true;/a\    vualtwarden.enable = true;' "$lab/vars.nix"
    }
    typo_remove() {
      sed -i '/vualtwarden\.enable = true;/d' "$lab/vars.nix"
    }
    # The same check CI runs before a push can reach the machine (its own
    # CI: .github/workflows/ci.yml's `nix flake check`); offline here too,
    # since the lab's chart downloads are already cached by its first
    # render (try.nix, above).
    check_demo() {
      (cd "$lab" && nix --extra-experimental-features "nix-command flakes" flake check) 2>&1
    }
    typo_shows_the_fix() {
      typo_add
      if out=$(check_demo); then
        echo "$out"
        echo "nix flake check passed with the typo still there -- it should have caught it." >&2
        return 1
      fi
      echo "$out"
      echo "$out" | grep -q 'did you mean apps.vaultwarden?' || {
        echo "nix flake check failed, but didn't name the fix." >&2
        return 1
      }
    }

    export work lab git_dir
    export NIXLAB_TRY_STATE="$work/state"
    export NIXLAB_TRY_CH1_DO="render_and_push 'add vaultwarden' && refresh_argocd"
    export NIXLAB_TRY_CH1_CHECK="curl_check vaultwarden.${domain} /alive"
    # Break the cluster (delete Vaultwarden's Deployment by hand) and the
    # machine (delete /etc/hostname by hand -- most of environment.etc,
    # hostname included, is a symlink into the read-only Nix store, so a
    # hand edit there is as likely to be "rm" as an overwrite) in one go;
    # data goes onto its volume first, so there's something to lose if
    # either didn't keep it.
    export NIXLAB_TRY_CH2_DO="ssh_run 'export KUBECONFIG=/etc/rancher/k3s/k3s.yaml; kubectl -n vaultwarden exec deploy/vaultwarden -c vaultwarden -- sh -c \"echo nothing-drifts > /data/nixlab-try-marker\" && kubectl -n vaultwarden delete deployment vaultwarden && sudo rm -f /etc/hostname'"
    # Argo CD's self-heal, not a push: nothing was committed, so there's
    # nothing for it to notice but the live state no longer matching.
    export NIXLAB_TRY_CH2_WAIT="ssh_run 'export KUBECONFIG=/etc/rancher/k3s/k3s.yaml; kubectl -n vaultwarden rollout status deploy/vaultwarden --timeout=5s'"
    export NIXLAB_TRY_CH2_THEN="ssh_run 'sudo reboot' >/dev/null 2>&1 || true; sleep 5; wait_for_ssh"
    export NIXLAB_TRY_CH2_CHECK="ssh_run 'export KUBECONFIG=/etc/rancher/k3s/k3s.yaml; [ \"\$(hostname)\" = ${masterHostname} ] && kubectl -n vaultwarden exec deploy/vaultwarden -c vaultwarden -- cat /data/nixlab-try-marker | grep -qx nothing-drifts'"
    export NIXLAB_TRY_CH3_DO="render_and_push 'vaultwarden: native' && refresh_argocd"
    # The real signal (modules/apps/handover): the retire Job, on the
    # Kubernetes side, has handed the data over -- waited for before the
    # node rebuilds itself, not just the push.
    export NIXLAB_TRY_CH3_WAIT="ssh_run 'KUBECONFIG=/etc/rancher/k3s/k3s.yaml kubectl -n vaultwarden get jobs -l nixlab.dev/handover=retire -o jsonpath=\"{.items[0].status.succeeded}\" 2>/dev/null | grep -qx 1'"
    export NIXLAB_TRY_CH3_THEN="( cd '$lab' && nix --extra-experimental-features \"nix-command flakes\" run .#upgrade )"
    export NIXLAB_TRY_CH3_CHECK="ssh_run 'systemctl is-active vaultwarden.service'"
    # Vaultwarden runs natively now (chapter 3): its per-app backup is a
    # systemd unit on the node (modules/nixos/native/apps/backups.nix),
    # triggered and restored the same way `nixlab backup`/`nixlab restore`
    # would, over SSH, from your workstation.
    export NIXLAB_TRY_CH4_DO="ssh_run 'echo nixlab-try-backup | sudo tee /var/lib/vaultwarden/nixlab-try-marker >/dev/null && sudo systemctl start nixlab-backup-vaultwarden.service'"
    export NIXLAB_TRY_CH4_THEN="ssh_run 'sudo rm -f /var/lib/vaultwarden/nixlab-try-marker && sudo nixlab-restore-app vaultwarden'"
    export NIXLAB_TRY_CH4_CHECK="ssh_run 'sudo cat /var/lib/vaultwarden/nixlab-try-marker | grep -qx nixlab-try-backup'"
    export NIXLAB_TRY_CH5_DO="typo_shows_the_fix"
    export NIXLAB_TRY_CH5_THEN="typo_remove"
    export NIXLAB_TRY_CH5_CHECK="check_demo >/dev/null"
    export -f render_and_push ssh_run curl_check refresh_argocd wait_for_ssh typo_add typo_remove check_demo typo_shows_the_fix
    python3 ${tour} run "$@"
  '';
}
