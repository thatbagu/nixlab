# nixlab init: repairs a repository's keys and secrets (nixlab start runs
# it for a new lab, nixlab doctor --fix when something is missing). Creates your age key and cluster SSH key,
# wires them into .sops.yaml and vars.nix, generates an encrypted
# secrets.yaml for the nodes, the cluster's own age key
# (nixlab secrets split-key), and the cluster's Secrets
# (secrets/k8s/, with nixlab secrets sync: passwords and WireGuard keys
# generated).
# Safe to re-run: nothing that already exists is overwritten.
#
# What gets generated is decided here from vars.nix; the script only asks the
# questions Nix can't answer, creates keys and calls sops.
{
  pkgs,
  lib,
  vars,
  mkTool,
  secretsPath,
  varsPath,
  secretsTool,
  library,
  ...
}:

let
  encrypted = lib.any (n: n.encrypt or false) (lib.attrValues vars.nodes);

  # The nodes' generated secrets (secrets.yaml): name -> length of the random
  # hex value. The cluster's Secrets are secrets/k8s/, made by
  # `nixlab secrets sync` (run below).
  random = {
    k3s_token = 32;
  }
  // lib.optionalAttrs encrypted {
    # Unlocks encrypted disks when the TPM doesn't (nixlab unlock).
    disk_encryption_passphrase = 32;
  };
in
(mkTool {
  name = "init";
  runtimeInputs = with pkgs; [
    age
    sops
    openssh
    openssl
    wireguard-tools
    mkpasswd
    gnused
    nix
  ];
  text = ''
    [[ $# -eq 0 ]] || { echo "usage: nixlab init" >&2; exit 2; }
    # Whether the settings changed since this tool was built (by the shape
    # below, or by nixlab start before it ran init): then what the cluster's
    # Secrets are is read again from them (sync, below).
    settings_changed=''${NIXLAB_SETTINGS_CHANGED:-0}

    SECRETS=${secretsPath}
    AGE_KEY=''${SOPS_AGE_KEY_FILE:-$HOME/.config/sops/age/keys.txt}
    SSH_KEY=$HOME/.ssh/nixlab-cluster

    step() { printf '\n\033[1m==> %s\033[0m\n' "$*"; }
    ok() { printf '    %s\n' "$*"; }

    # --- 0. the lab's shape ----------------------------------------------------
    # Only while the settings still have the template's shape (profile =
    # "cluster", no kubernetes.enable): one machine, simple (no Kubernetes) or
    # with it, or a cluster. NIXLAB_SHAPE=simple|single|cluster answers
    # without a terminal; without either, the settings stay as they are.
    if grep -q '^  profile = "cluster";' ${varsPath} && ! grep -q 'kubernetes.enable' ${varsPath}; then
      shape=''${NIXLAB_SHAPE:-}
      if [[ -z "$shape" && -t 0 ]]; then
        step "your lab"
        read -r -p "    One machine (1) or several (2)? [1] " machines
        if [[ "''${machines:-1}" == 2* ]]; then
          shape=cluster
        else
          ok "Simple: no Kubernetes. Lighter; your apps run natively, behind a gateway with HTTPS."
          ok "Kubernetes: failover, single sign-on, more to run."
          read -r -p "    Simple (s) or Kubernetes (k)? [s] " kind
          if [[ "''${kind:-s}" == [kK]* ]]; then shape=single; else shape=simple; fi
        fi
      fi
      case "$shape" in
        simple)
          sed -i 's|^  profile = "cluster";|  profile = "single";\n  kubernetes.enable = false;  # apps run natively, no k3s (docs: Without Kubernetes)|' ${varsPath}
          settings_changed=1
          ok "one machine, no Kubernetes (${varsPath}: profile, kubernetes.enable)" ;;
        single)
          sed -i 's|^  profile = "cluster";|  profile = "single";|' ${varsPath}
          settings_changed=1
          ok "one machine, with Kubernetes (${varsPath}: profile)" ;;
        cluster|"") ;;
        *) echo "NIXLAB_SHAPE is simple, single or cluster, not \"$shape\"" >&2; exit 1 ;;
      esac
    fi

    # --- 1. age key -----------------------------------------------------------
    step "age key (encrypts secrets.yaml)"
    if [[ -f "$AGE_KEY" && ! -r "$AGE_KEY" ]]; then
      echo "$AGE_KEY exists but isn't readable by you. Fix its permissions, or point SOPS_AGE_KEY_FILE at your key." >&2
      exit 1
    elif [[ -f "$AGE_KEY" ]]; then
      ok "using existing $AGE_KEY"
    else
      mkdir -p "$(dirname "$AGE_KEY")"
      age-keygen -o "$AGE_KEY" 2>/dev/null
      chmod 600 "$AGE_KEY"
      ok "created $AGE_KEY"
      ok "BACK IT UP somewhere offline: without it your secrets can't be decrypted."
      # A paper (or QR) backup, printed to this terminal only, with its own
      # confirmation step (nixlab doctor checks for it): skipped quietly
      # without one to ask in, or if it's declined (run it later: nixlab
      # secrets backup-key).
      if [[ -t 0 && -t 1 ]]; then
        ${secretsTool}/bin/nixlab-secrets backup-key || ok "Skipped for now: nixlab secrets backup-key, any time"
      else
        ok "A paper/QR backup of it: nixlab secrets backup-key (needs a terminal)"
      fi
    fi
    AGE_PUB=$(age-keygen -y "$AGE_KEY")
    if grep -q 'age1REPLACE_WITH_YOUR_AGE_PUBLIC_KEY' .sops.yaml; then
      sed -i "s|age1REPLACE_WITH_YOUR_AGE_PUBLIC_KEY|$AGE_PUB|" .sops.yaml
      ok "wrote your public key into .sops.yaml"
    elif grep -qF "$AGE_PUB" .sops.yaml; then
      ok ".sops.yaml already uses this key"
    else
      ok "WARNING: .sops.yaml lists a different key than $AGE_KEY; leaving it alone"
    fi

    # --- 2. cluster SSH key ---------------------------------------------------
    step "cluster SSH key (Colmena and you log into the nodes with it)"
    if [[ -f "$SSH_KEY" ]]; then
      ok "using existing $SSH_KEY"
    else
      mkdir -p "$HOME/.ssh"
      ssh-keygen -q -t ed25519 -N "" -C "nixlab-cluster" -f "$SSH_KEY"
      ok "created $SSH_KEY (add it to your ssh-agent or ~/.ssh/config for *.local)"
    fi
    SSH_PUB=$(cat "$SSH_KEY.pub")
    if grep -q 'REPLACE_WITH_YOUR_PUBLIC_KEY' ${varsPath}; then
      sed -i "s|clusterSshKey = \".*\";|clusterSshKey = \"$SSH_PUB\";|" ${varsPath}
      ok "wrote the public key into ${varsPath} (clusterSshKey)"
    else
      ok "${varsPath} already has a clusterSshKey"
    fi

    # --- 3. secrets.yaml ------------------------------------------------------
    step "secrets ($SECRETS)"
    if [[ -f "$SECRETS" ]]; then
      ok "already exists (see and change it with: nixlab secrets list, nixlab secrets set <name>)"
      # Settings changed since (say, a node now encrypted): add the generated
      # secrets it lacks; existing values stay.
      ${lib.concatStrings (
        lib.mapAttrsToList (name: len: ''
          if ! SOPS_AGE_KEY_FILE="$AGE_KEY" sops -d --extract '["${name}"]' "$SECRETS" >/dev/null 2>&1; then
            SOPS_AGE_KEY_FILE="$AGE_KEY" sops set "$SECRETS" '["${name}"]' "\"$(openssl rand -hex ${toString len})\""
            ok "added ${name}"
          fi
        '') random
      )}
    else
      ok "Answer a few questions; everything else is generated."

      while true; do
        read -r -s -p "    Password for your user on the nodes (sudo/console): " pw1; echo
        read -r -s -p "    Again: " pw2; echo
        [[ -n "$pw1" && "$pw1" == "$pw2" ]] && break
        echo "    Empty or not matching, try again."
      done
      user_hash=$(printf '%s' "$pw1" | mkpasswd -m sha-512 --stdin)
      unset pw1 pw2



      # Plaintext only ever exists in this pipe: sops encrypts from stdin.
      {
        ${lib.concatStrings (
          lib.mapAttrsToList (name: len: ''
            printf '${name}: "%s"\n' "$(openssl rand -hex ${toString len})"
          '') random
        )}
        printf "user_password: '%s'\n" "$user_hash"
        printf 'private_ssh_key: |\n'
        sed 's/^/  /' "$SSH_KEY"
      } | sops --encrypt --filename-override "$SECRETS" /dev/stdin > "$SECRETS.tmp"
      mv "$SECRETS.tmp" "$SECRETS"
      ok "created and encrypted $SECRETS"
    fi

    # --- 4. the cluster's Secrets --------------------------------------------
    # The cluster's own age key first (cluster_age_key in secrets.yaml, a
    # recipient of secrets/k8s/ only): the cluster never gets yours, which
    # also opens secrets.yaml (docs/secrets.md).
    step "the cluster's age key (decrypts secrets/k8s/, not secrets.yaml)"
    if ! SOPS_AGE_KEY_FILE="$AGE_KEY" ${secretsTool}/bin/nixlab-secrets split-key --quiet; then
      ok "WARNING: the cluster has no key of its own yet (see above): fix that, then run nixlab secrets split-key"
    fi
    step "the cluster's Secrets (secrets/k8s/)"
    ok "Passwords and keys are generated; you're asked only for values from elsewhere."
    # This tool knows the Secrets of the settings it was built from: after
    # they changed, the repo's own secrets tool, evaluated now, knows the
    # right ones (no Kubernetes: none; no Cloudflare: no token).
    fresh=0
    ${lib.optionalString (!library) ''
      if [[ $settings_changed == 1 ]]; then
        evallog=$(mktemp)
        if nix eval --raw .#apps.${pkgs.stdenv.hostPlatform.system}.secrets.program >/dev/null 2>"$evallog"; then
          fresh=1
        else
          ok "WARNING: couldn't evaluate your repo with the new settings ($(tail -1 "$evallog")):"
          ok "syncing with the settings init started with; run nixlab secrets sync again once it evaluates."
        fi
        rm -f "$evallog"
      fi
    ''}
    if [[ $fresh == 1 ]]; then
      SOPS_AGE_KEY_FILE="$AGE_KEY" nix run .#secrets -- sync --no-nodes
    else
      SOPS_AGE_KEY_FILE="$AGE_KEY" ${secretsTool}/bin/nixlab-secrets sync --no-nodes
    fi
    ok "(Grafana's, with monitoring on: nixlab secrets get grafana_admin_password)"

    # --- the leak guard -------------------------------------------------------
    # template/.githooks/pre-commit: no secrets in plain text in a commit.
    if [[ -f .githooks/pre-commit ]] && git rev-parse --git-dir >/dev/null 2>&1; then
      chmod +x .githooks/pre-commit
      git config core.hooksPath .githooks
      ok "the leak guard checks every commit for secrets in plain text"
    fi

    # --- updates --------------------------------------------------------------
    # Renovate (renovate.json5, .github/workflows/renovate.yml) or the
    # built-in weekly workflow (.github/workflows/update.yml): keep one.
    if [[ -f renovate.json5 && -f .github/workflows/update.yml ]]; then
      step "updates"
      choice=r
      if [[ -t 0 ]]; then
        read -r -p "    Updates by Renovate (r, recommended) or the built-in weekly workflow (w)? [r] " choice
      fi
      if [[ "''${choice:-r}" == [wW]* ]]; then
        rm -f renovate.json5 .github/workflows/renovate.yml .github/workflows/renovate-fix.yml
        ok "weekly updates (.github/workflows/update.yml)"
      else
        rm -f .github/workflows/update.yml
        ok "Renovate (.github/workflows/renovate.yml): add a RENOVATE_TOKEN secret, see that file"
      fi
    fi

    # --- next steps -----------------------------------------------------------
    step "Next"
    cat <<EOF
        Your keys and secrets are in place.
        A new lab:      nixlab start (asks the rest and installs your first machine)
        A machine more: nixlab add-node <name> root@<IP>
        Check it all:   nixlab doctor
    EOF
  '';
})
// {
  # For the tests: every secret init writes.
  # The nodes' generated secrets (nixlab doctor checks secrets.yaml has them).
  generatedNames = lib.attrNames random;
  secretNames = lib.attrNames random ++ [
    "user_password"
    "private_ssh_key"
    "cluster_age_key"
  ];
}
