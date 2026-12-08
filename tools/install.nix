# nixlab install <node> <target> [options]: install a node over SSH,
# from any machine with Nix (Linux, macOS, WSL), with nixos-anywhere. The
# target runs any Linux with SSH (a NixOS installer, an Ubuntu live USB, an
# existing system); nixos-anywhere switches it into a NixOS installer itself.
# It reads the hardware config off the machine (if hosts/<node>/ has none),
# partitions the disk with disko, installs the node's configuration, places
# your age key so its secrets decrypt from the first boot, and reboots. The
# hardware config it read is committed and pushed (--no-commit: not).
# With nodes.<name>.encrypt: the disk is encrypted with the recovery
# passphrase from secrets.yaml, and the machine's TPM is enrolled so the node
# boots unattended (docs/encryption.md).
{
  pkgs,
  lib,
  vars,
  mkTool,
  secretsPath,
  varsPath,
  saveHelpers,
  hostsDir,
  ...
}:

let
  nodes = lib.mapAttrs (name: n: {
    inherit (n) hostname disk;
    encrypt = n.encrypt or false;
  }) vars.nodes;
  # Typed, with their defaults (modules/vars/options.nix).
  enc = vars.diskEncryption;
in
mkTool {
  name = "install";
  runtimeInputs = with pkgs; [
    nixos-anywhere
    openssh
    coreutils
    gnugrep
    sops
    git
  ];
  text = ''
    usage() {
      cat <<'EOF'
    Usage: nixlab install <node> <target> [--yes] [--dry-run] [--no-commit] [nixos-anywhere options]

      <node>    a node in vars.nix
      <target>  how to reach the machine over SSH: root@192.168.1.20, or a user
                with sudo (nixos-anywhere asks for its password if needed)
      --yes     don't ask before erasing the disk
      --dry-run print what would run, change nothing
      --no-commit
                don't commit and push the hardware config it reads off the
                machine (hosts/<hostname>/), as it does by default

    Any other options go to nixos-anywhere, e.g. -i ~/.ssh/key, or
    --build-on remote to build on the target (automatic when needed, e.g. on macOS).
    EOF
    }
    [[ $# -ge 2 ]] || { usage; exit 1; }
    clusterSshKey=${lib.escapeShellArg vars.clusterSshKey}
    if [[ $clusterSshKey == *REPLACE_WITH_YOUR_PUBLIC_KEY* ]]; then
      echo "nixlab install: clusterSshKey in vars.nix is still the template's placeholder: you couldn't log in to the node after installing." >&2
      echo "  Put your SSH public key there (cat ~/.ssh/id_ed25519.pub), or run nixlab doctor --fix, which does it." >&2
      exit 1
    fi
    node=$1; target=$2; shift 2

    yes=0; dry=0; no_commit=0; storePaths=0; rest=(); ssh=(); phases=kexec,disko,install,reboot
    while [[ $# -gt 0 ]]; do
      case "$1" in
        --yes) yes=1 ;;
        --dry-run) dry=1 ;;
        --no-commit) no_commit=1 ;;
        --store-paths) storePaths=1; rest+=("$1") ;;
        --phases) phases=$2; shift ;;
        # Also for the TPM enrollment's own SSH connection.
        -i) ssh+=(-i "$2"); rest+=("$1" "$2"); shift ;;
        --ssh-option) ssh+=(-o "$2"); rest+=("$1" "$2"); shift ;;
        --ssh-port) ssh+=(-p "$2"); rest+=("$1" "$2"); shift ;;
        *) rest+=("$1") ;;
      esac
      shift
    done
    # The reboot comes last, after the TPM enrollment.
    reboot=0
    [[ ",$phases," == *,reboot,* ]] && reboot=1
    phases=$(tr ',' '\n' <<<"$phases" | grep -vx reboot | paste -sd, -)

    # The node's hostname and disk, from vars.nix.
    hostname=""; disk=""; encrypt=0
    case "$node" in
    ${lib.concatStrings (
      lib.mapAttrsToList (name: n: ''
        ${lib.escapeShellArg name}${
          lib.optionalString (n.hostname != name) "|${lib.escapeShellArg n.hostname}"
        }) node=${lib.escapeShellArg name}; hostname=${lib.escapeShellArg n.hostname}; disk=${lib.escapeShellArg n.disk}; encrypt=${
          if n.encrypt then "1" else "0"
        } ;;
      '') nodes
    )}
    esac
    if [[ -z "$hostname" ]]; then
      echo "No node \"$node\" in vars.nix (nodes: ${
        if nodes == { } then "none yet" else lib.concatStringsSep ", " (lib.attrNames nodes)
      })." >&2
      exit 1
    fi

    # Your age key goes onto the node, so it can decrypt secrets.yaml.
    AGE_KEY=''${SOPS_AGE_KEY_FILE:-$HOME/.config/sops/age/keys.txt}
    [[ -r "$AGE_KEY" ]] || { echo "Can't read your age key at $AGE_KEY (run nixlab doctor --fix, or set SOPS_AGE_KEY_FILE)." >&2; exit 1; }
    extra=$(mktemp -d)
    trap 'rm -rf "$extra"' EXIT
    install -D -m 0400 "$AGE_KEY" "$extra/persist/etc/sops-nix/keys.txt"

    # Encryption: the recovery passphrase formats the disk (it's only in the
    # installer's /tmp, never on the node's disk), and the boot stage gets
    # an SSH host key for remote unlock.
    encArgs=()
    if [[ $encrypt = 1 ]]; then
      keyfile=$(mktemp)
      trap 'rm -rf "$extra" "$keyfile"' EXIT
      if ! SOPS_AGE_KEY_FILE="$AGE_KEY" sops -d --extract '["disk_encryption_passphrase"]' ${secretsPath} > "$keyfile" 2>/dev/null || [[ ! -s "$keyfile" ]]; then
        echo "$node is encrypted (nodes.$node.encrypt), but ${secretsPath} has no disk_encryption_passphrase (docs: Encryption at rest)." >&2
        exit 1
      fi
      encArgs=(--disk-encryption-keys /tmp/disk.key "$keyfile")
      ${lib.optionalString enc.remoteUnlock ''
        mkdir -p "$extra/persist/etc/secrets/initrd"
        ssh-keygen -q -t ed25519 -N "" -C "$hostname boot stage" -f "$extra/persist/etc/secrets/initrd/ssh_host_ed25519_key"
      ''}
    fi

    # Read the hardware config off the machine when the repo has none yet.
    hw="${hostsDir}/$hostname/hardware-configuration.nix"
    gen=()
    if [[ ! -f "$hw" ]]; then
      mkdir -p "${hostsDir}/$hostname"
      gen=(--generate-hardware-config nixos-generate-config "$hw")
      echo "${hostsDir}/$hostname/ has no hardware config yet: it'll be read from the machine."
    fi

    # path: so the flake sees files git doesn't know yet (the hardware config).
    flake=()
    [[ $storePaths = 1 ]] || flake=(--flake "path:$PWD#$node")
    cmd=(nixos-anywhere "''${flake[@]}" --target-host "$target" --phases "$phases" --extra-files "$extra" "''${encArgs[@]}" "''${gen[@]}" "''${rest[@]}")

    if [[ $dry = 1 ]]; then
      printf '%q ' "''${cmd[@]}"; echo
      echo "(the age key would be placed at /persist/etc/sops-nix/keys.txt, mode 0400)"
      [[ $encrypt = 0 ]] || echo "(the disk would be encrypted${
        if enc.tpm then ", and the TPM enrolled to unlock it" else ""
      })"
      [[ $reboot = 0 ]] || echo "(then the machine reboots)"
      exit 0
    fi

    # A running nixlab node (or any system with security.protectKernelImage)
    # refuses kexec until it reboots: say so now, not after the SSH dance.
    if [[ ",$phases," == *,kexec,* ]] \
      && [[ $(ssh "''${ssh[@]}" "$target" cat /proc/sys/kernel/kexec_load_disabled 2>/dev/null) == 1 ]]; then
      cat >&2 <<EOF
    $target has kexec disabled (kernel.kexec_load_disabled = 1), so it can't
    switch into the installer. A running nixlab node does this on purpose
    (security.protectKernelImage); it lasts until the machine reboots.

    Boot the machine from a NixOS installer USB instead and run this again
    against it (docs: Adding Nodes).
    EOF
      exit 1
    fi

    if [[ $yes != 1 ]]; then
      echo "This ERASES $disk on $target and installs the node \"$node\" there."
      read -r -p "Type the node's name to continue: " answer
      [[ "$answer" = "$node" ]] || { echo "Cancelled."; exit 1; }
    fi

    ${saveHelpers}
    save_check "${hostsDir}/$hostname"
    "''${cmd[@]}"

    # nixos-anywhere logs in as root after switching to its installer.
    root="root@''${target#*@}"
    # What's left to do by hand, when a step after the install couldn't run:
    # then this ends with that, not "Installed".
    todo=()
    if [[ $encrypt = 1 ]]; then
      ${
        if enc.tpm then
          ''
            # (ssh's own failure, 255, isn't "no TPM": then nothing was tried.)
            tpm=0
            ssh "''${ssh[@]}" "$root" 'test -e /dev/tpmrm0 || test -e /dev/tpm0' || tpm=$?
            if [[ $tpm = 0 ]]; then
              ssh "''${ssh[@]}" "$root" systemd-cryptenroll --tpm2-device=auto --tpm2-pcrs=7 \
                --unlock-key-file=/tmp/disk.key /dev/disk/by-partlabel/disk-main-root
              echo "The TPM unlocks the disk at boot."
            elif [[ $tpm = 255 ]]; then
              echo "ERROR: couldn't reach $root to enroll the TPM; the disk will ask for its passphrase at every boot until it's enrolled." >&2
              todo+=("enroll the TPM, on the node once it's up: sudo systemd-cryptenroll --tpm2-device=auto --tpm2-pcrs=7 /dev/disk/by-partlabel/disk-main-root (it asks for the passphrase)")
            else
              echo "WARNING: this machine has no TPM (or it's off in the firmware): it will ask for the passphrase at every boot${
                if enc.remoteUnlock then " (ssh -p 2222 root@<node>)" else ""
              }." >&2
            fi
          ''
        else
          ''
            echo "The disk asks for its passphrase at every boot${
              if enc.remoteUnlock then " (ssh -p 2222 root@<node>)" else ""
            }."
          ''
      }
    fi
    if [[ $reboot = 1 ]]; then
      # In the background, a moment later: the connection ends cleanly, so a
      # failure here is ssh's own (the machine didn't get the reboot).
      if ! ssh "''${ssh[@]}" "$root" 'nohup sh -c "sleep 2; reboot" </dev/null >/dev/null 2>&1 &'; then
        echo "ERROR: couldn't reach $root to reboot it." >&2
        todo+=("reboot it (it's still in the installer; it boots into the new system)")
      fi
    fi

    # The node's files, committed and pushed: its hardware config, and its
    # entry in vars.nix if that isn't committed yet (an add-node whose
    # install failed the first time).
    # vars.nix goes along only when the node's one-line entry is all that
    # changed in it (add-node's); with other changes of yours, it's yours.
    commit_node() {
      local paths=("${hostsDir}/$hostname") msg="hosts: $hostname" changed=""
      if git rev-parse -q --verify HEAD >/dev/null 2>&1; then
        changed=$(git diff HEAD -- ${varsPath} 2>/dev/null | grep -E '^[+-]' | grep -vE '^(\+\+\+|---) ' || true)
      fi
      if [[ -n $changed ]] && grep -qF "hostname = \"$hostname\"" <<<"$changed"; then
        if [[ $(wc -l <<<"$changed") == 1 && $changed == +* ]]; then paths+=(${varsPath}); msg="nodes: add $node"
        else echo "${varsPath} had changes of yours before this, so it isn't committed: review and commit it yourself (git diff HEAD ${varsPath})."; fi
      fi
      save "$msg" "''${paths[@]}"
    }

    echo
    if [[ ''${#todo[@]} -gt 0 ]]; then
      echo "$node is installed on the disk, but not done; still to do by hand:" >&2
      printf '  - %s\n' "''${todo[@]}" >&2
      commit_node || true
      exit 1
    fi
    echo "Installed $node."
    commit_node
  '';
}
