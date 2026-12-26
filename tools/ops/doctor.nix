# nixlab doctor [--fix] [--no-commit]: checks your repository and the
# machines before (or after) installing, and says how to fix each problem.
# Changes nothing, unless --fix: then it makes the fixes it knows itself
# and says what it changed:
# - missing keys or secrets (no age key, .sops.yaml without it, no
#   secrets.yaml or a generated secret it lacks, the template's SSH key):
#   nixlab init (internal), which creates only what's missing;
# - the leak guard off: git config core.hooksPath .githooks;
# - Secret files your settings need that don't exist yet: nixlab secrets
#   sync --generated-only;
# - settings a release renamed (tools/data/migrations.nix), rewritten in vars.nix
#   only when the rewrite is unambiguous and checked; otherwise it says what
#   to change;
# - your own catalog entries still written with native.state, stateMap or
#   noBackup (tools/data/catalog-migrate.nix), rewritten as volumes only when
#   that's mechanical (one literal volume, nothing else reading the old
#   keys), shown as a diff; otherwise it says what to change by hand.
# What changed is committed and pushed (saveHelpers; --no-commit: not).
#
# --report [--out <file>]: none of the above -- a paste-able support bundle
# for a bug report instead (tools/ops/doctor-report.sh), printed (or saved
# with --out): your version, vars.nix (every secret-ish value redacted),
# nixlab status, nixlab doctor, and each node's platform and recent
# failing logs, over the SSH relay nixlab status and nixlab logs already
# use (cluster.shell). Refuses to print (the leak guard, one more time)
# if anything in the bundle still looks like a secret.
{
  pkgs,
  lib,
  nixlab,
  vars,
  mkTool,
  saveHelpers,
  secretsPath,
  varsPath,
  secretsData ? null,
  initTool,
  secretsTool,
  statusTool,
  # Reaching the nodes and the cluster (tools/nodes/cluster.nix, built once
  # by tools/default.nix: shared with status, logs, backup, restore and ca).
  cluster,
  ...
}:

let
  addressOf = nixlab.nodes.sshAddress;
  # The Secret files your settings need (secrets/k8s/<file>.yaml).
  secretFiles =
    if secretsData == null then
      [ ]
    else
      lib.unique (
        map (s: s.file) (lib.filter (s: s.keys != [ ] && s.file != "@nodes") secretsData.declared)
      );
  # hostname|address, one per node (doctor-report.sh): what it reaches over
  # SSH on its own, the same as nixlab status and nixlab logs.
  nodePairs = lib.concatMapStringsSep " " (n: lib.escapeShellArg "${n.hostname}|${addressOf n}") (
    lib.attrValues vars.nodes
  );
in
mkTool {
  name = "doctor";
  runtimeInputs =
    (with pkgs; [
      sops
      age
      openssh
      git
      coreutils
      gnugrep
      gnused
      findutils
      jq
      nix
      nixfmt
    ])
    ++ [ statusTool ];
  text = ''
    usage() { echo "usage: nixlab doctor [--fix] [--no-commit] [--report [--out <file>]]" >&2; exit 2; }
    fix=0 no_commit=0 report=0 out=""
    while [[ $# -gt 0 ]]; do
      case "$1" in
        --fix) fix=1; shift ;;
        --no-commit) no_commit=1; shift ;;
        --report) report=1; shift ;;
        --out) out=''${2:-}; [[ -n "$out" ]] || usage; shift 2 ;;
        *) usage ;;
      esac
    done
    [[ $report == 1 || -z "$out" ]] || usage
    AGE_KEY=''${SOPS_AGE_KEY_FILE:-$HOME/.config/sops/age/keys.txt}
    ${cluster.shell}
    if [[ $report == 1 ]]; then
  ''
  +
    builtins.replaceStrings
      [
        "@LEAK_GUARD@"
        "@VARS_PATH@"
        "@PLATFORM@"
        "@KUBECONFIG@"
        "@KUBERNETES@"
        "@NODE_PAIRS@"
      ]
      [
        "${../../template/.githooks/pre-commit}"
        varsPath
        (if vars.kubernetes.enable then "Kubernetes" else "native")
        cluster.kubeconfig
        (if vars.kubernetes.enable then "1" else "")
        nodePairs
      ]
      (builtins.readFile ./doctor-report.sh)
  + ''
        exit 0
      fi
      problems=0
    # The fixes --fix can make, and how many problems each one fixes.
    fixes=()
    declare -A fixing=()
    ok() { printf '  \033[32m✓\033[0m %s\n' "$*"; }
    # bad <problem> <how to fix it> [<the fix --fix makes>]
    bad() {
      problems=$((problems + 1))
      if [[ -n "''${3:-}" ]]; then
        printf '  \033[31m✗\033[0m %s\n      fix: %s (nixlab doctor --fix does it)\n' "$1" "$2"
        [[ -n "''${fixing[$3]:-}" ]] || fixes+=("$3")
        fixing[$3]=$((''${fixing[$3]:-0} + 1))
      else
        printf '  \033[31m✗\033[0m %s\n      fix: %s\n' "$1" "$2"
      fi
    }
    step() { printf '\n%s\n' "$*"; }

    step "Keys"
    if [[ -r "$AGE_KEY" ]]; then
      pub=$(age-keygen -y "$AGE_KEY" 2>/dev/null | tail -1)
      ok "age key ($AGE_KEY)"
      if grep -qF "$pub" .sops.yaml 2>/dev/null; then ok ".sops.yaml encrypts for it"
      elif grep -q 'age1REPLACE_WITH_YOUR_AGE_PUBLIC_KEY' .sops.yaml 2>/dev/null; then bad ".sops.yaml doesn't list your age key yet ($pub)" "add it to .sops.yaml" init
      else bad ".sops.yaml doesn't list your age key ($pub)" "nixlab rekey after a key change, or the right key in SOPS_AGE_KEY_FILE"; fi
    else
      bad "no age key at $AGE_KEY" "create one, or point SOPS_AGE_KEY_FILE at yours" init
    fi

    step "Secrets"
    if [[ ! -f ${secretsPath} ]]; then bad "no ${secretsPath}" "create it" init
    elif ! grep -q 'ENC\[' ${secretsPath}; then bad "${secretsPath} isn't encrypted" "sops -e -i ${secretsPath}"
    elif SOPS_AGE_KEY_FILE="$AGE_KEY" sops -d ${secretsPath} >/dev/null 2>&1; then
      ok "${secretsPath} decrypts"
      # The generated ones your settings need (a node encrypted since, ...).
      generated=(${lib.concatStringsSep " " initTool.generatedNames})
      for s in "''${generated[@]}"; do
        SOPS_AGE_KEY_FILE="$AGE_KEY" sops -d --extract "[\"$s\"]" ${secretsPath} >/dev/null 2>&1 \
          || bad "${secretsPath} has no $s (a setting that needs it was turned on since)" "add it" init
      done
    else bad "${secretsPath} doesn't decrypt with your key" "the right key in SOPS_AGE_KEY_FILE, or nixlab rekey"; fi
    if [[ -d secrets/k8s ]]; then
      while IFS= read -r f; do
        grep -q '^sops:' "$f" || bad "$f isn't encrypted" "sops -e -i $f"
      done < <(find secrets/k8s -name '*.yaml')
      ok "secrets/k8s/: $(find secrets/k8s -name '*.yaml' | wc -l) Secrets"
    fi
    # The Secret files your settings need that don't exist (yet).
    missing_secrets() {
      local f files=(${lib.concatMapStringsSep " " lib.escapeShellArg secretFiles})
      for f in "''${files[@]}"; do
        [[ -f "secrets/k8s/$f.yaml" ]] || printf '%s ' "$f"
      done
    }
    if [[ -f .sops.yaml && -n "$(missing_secrets)" ]]; then
      bad "Secrets your settings need don't exist yet: $(missing_secrets)" "nixlab secrets sync --generated-only (generated values; nixlab secrets sync asks for values from elsewhere)" secrets
    fi

    step "Leaks"
    if git rev-parse --git-dir >/dev/null 2>&1; then
      if out=$(bash ${../../template/.githooks/pre-commit} --all 2>&1); then ok "no secrets in plain text in the repository"
      else bad "secrets in plain text: $(grep '✗' <<<"$out" | head -5 | tr '\n' ' ')" "encrypt or remove them, then rotate anything that was pushed"; fi
      if [[ "$(git config core.hooksPath)" == .githooks ]]; then ok "the leak guard runs on every commit"
      elif [[ -f .githooks/pre-commit ]]; then bad "the leak guard isn't on" "git config core.hooksPath .githooks" hooks
      else bad "the leak guard isn't on, and .githooks/pre-commit is missing" "copy .githooks/ from nixlab's template, then git config core.hooksPath .githooks"; fi
    fi

    step "Configuration"
    ${
      if lib.hasInfix "REPLACE_WITH_YOUR_PUBLIC_KEY" vars.clusterSshKey then
        ''bad "clusterSshKey is still the template's placeholder: you couldn't log in to the nodes" "put your SSH public key in vars.nix (cat ~/.ssh/id_ed25519.pub)" init''
      else
        ''ok "clusterSshKey is set"''
    }
    ${lib.optionalString (vars.cloudflare.enable && vars.domain == "yourdomain.example.com")
      ''bad "domain is still the template's example (yourdomain.example.com), with Cloudflare on" "your domain on Cloudflare in vars.nix, or cloudflare.enable = false with domain = \"home.arpa\""''
    }
    # Settings a release renamed or removed (tools/migrations.nix).
    migrations() { nix-instantiate --eval --strict --json ${../data/migrations.nix} --arg path "$PWD/$1" 2>/dev/null; }
    if found=$(migrations ${varsPath}); then
      while IFS=$'\t' read -r auto message how; do
        if [[ $auto == 1 ]]; then bad "$message" "$how" migrate; else bad "$message" "$how"; fi
      done < <(jq -r '.[] | [(if .sed then 1 else 0 end), .message, .fix] | @tsv' <<<"$found")
      [[ $(jq length <<<"$found") != 0 ]] || ok "no settings from older releases"
    else
      echo "  · couldn't read ${varsPath} on its own to look for settings from older releases"
    fi
    # Your own catalog entries still written with native.state, stateMap or
    # noBackup (tools/catalog-migrate.nix): one with exactly one volume,
    # written literally, doctor --fix rewrites as volumes; the rest it
    # names, for you to change by hand.
    catalogFiles() {
      [[ -d catalog ]] || return 0
      find catalog -maxdepth 1 -name '*.nix' -not -name '_*'
      find catalog -mindepth 2 -maxdepth 2 -name default.nix -not -path 'catalog/_*/*' 2>/dev/null
    }
    catalogMigrate() { nix-instantiate --eval --strict --json --argstr file "$PWD/$1" -A result ${../data/catalog-migrate.nix} 2>/dev/null; }
    catalogIssues=0
    while IFS= read -r f; do
      [[ -n "$f" ]] || continue
      out=$(catalogMigrate "$f") || { echo "  · couldn't read $f on its own to look for native.state, stateMap or noBackup"; continue; }
      [[ "$(jq -r '.detected' <<<"$out")" == true ]] || continue
      catalogIssues=$((catalogIssues + 1))
      if [[ "$(jq -r '.fixable' <<<"$out")" == true ]]; then
        bad "$f still has native.state, stateMap or noBackup" "rewrite it as volumes.<name> = { size; native; kubernetes ? native; backup ? true; }: docs/catalog-entries.md" catalog-volumes
      else
        bad "$f still has native.state, stateMap or noBackup" "$(jq -r '.reason' <<<"$out")"
      fi
    done < <(catalogFiles)
    [[ $catalogIssues -gt 0 ]] || ok "no catalog entries of yours from older releases"
    if out=$(nix eval --raw .#nixidyEnvs.x86_64-linux.homelab.environmentPackage.drvPath 2>&1 >/dev/null); then ok "vars.nix evaluates and renders"
    else bad "the render fails: $(grep -E 'error|  - ' <<<"$out" | head -5 | tr '\n' ' ')" "read the messages above; nixlab render shows everything"; fi
    if git ls-remote --exit-code ${lib.escapeShellArg vars.gitRepository} >/dev/null 2>&1; then ok "gitRepository is reachable (${vars.gitRepository})"
    else bad "gitRepository isn't reachable: ${vars.gitRepository}" "push this repo there; the nodes and the cluster read it (a public repo, or credentials: docs/updates.md)"; fi

    step "Nodes (over SSH)"
    ${
      if vars.nodes == { } then
        ''bad "no nodes in vars.nix" "add them: nixlab add-node <name> root@<IP> (docs/adding-nodes.md)"''
      else
        lib.concatMapStrings (n: ''
          if on ${lib.escapeShellArg (addressOf n)} true 2>/dev/null; then ok "${n.hostname}: reachable at ${addressOf n}"
          else echo "  · ${n.hostname}: not reachable at ${addressOf n} (fine before it's installed: nixlab install ${n.hostname} root@<its IP>; asleep: nixlab wake ${n.hostname})"; fi
        '') (lib.attrValues vars.nodes)
    }

    if [[ $fix == 1 && ''${#fixes[@]} -gt 0 ]]; then
      step "Fixing"
      ${saveHelpers}
      paths=(${varsPath} .sops.yaml ${secretsPath} secrets/k8s renovate.json5 .github/workflows/update.yml .github/workflows/renovate.yml catalog)
      save_check "''${paths[@]}"
      done_list=()
      fixed() { ok "$1"; done_list+=("$2"); problems=$((problems - ''${fixing[$3]})); }
      for f in "''${fixes[@]}"; do
        case $f in
          init)
            if [[ ! -f ${secretsPath} && ! -t 0 ]]; then
              echo "  · keys and secrets: creating them asks for your nodes' password, so it needs a terminal: run nixlab doctor --fix in one"
            elif SOPS_AGE_KEY_FILE="$AGE_KEY" ${initTool}/bin/nixlab-init; then
              fixed "created the missing keys and secrets" "keys and secrets" init
            else
              echo "  · creating the keys and secrets stopped (see above)"
            fi ;;
          hooks)
            chmod +x .githooks/pre-commit
            git config core.hooksPath .githooks
            fixed "turned the leak guard on (git config core.hooksPath .githooks)" "leak guard" hooks ;;
          secrets)
            if ! ${secretsTool}/bin/nixlab-secrets sync --generated-only; then
              echo "  · nixlab secrets sync --generated-only stopped (see above)"
            elif [[ -n "$(missing_secrets)" ]]; then
              done_list+=("generated Secrets")
              echo "  · still missing: $(missing_secrets)(values from elsewhere: nixlab secrets sync asks for them)"
            else
              fixed "created the missing Secrets (nixlab secrets sync --generated-only)" "generated Secrets" secrets
            fi ;;
          migrate)
            # One rewrite at a time, on a copy, kept only when it's right:
            # the finding gone and its check true.
            renamed=0
            todo=$(migrations ${varsPath} | jq -c '[.[] | select(.sed)]')
            for i in $(seq 0 $(($(jq length <<<"$todo") - 1))); do
              field() { jq -r --argjson i "$i" --arg f "$1" '.[$i][$f]' <<<"$todo"; }
              mid=$(field id) program=$(field sed) check=$(field check) message=$(field message)
              cp ${varsPath} ${varsPath}.fix
              if sed -E -i "$program" ${varsPath}.fix \
                && [[ "$(nix-instantiate --eval -E "let v = import $PWD/${varsPath}.fix; in $check" 2>/dev/null)" == true ]] \
                && after=$(migrations ${varsPath}.fix) && ! jq -e --arg id "$mid" 'any(.[]; .id == $id)' <<<"$after" >/dev/null; then
                mv ${varsPath}.fix ${varsPath}
                ok "rewrote ${varsPath}: $message"
                renamed=$((renamed + 1))
              else
                rm -f ${varsPath}.fix
                echo "  · couldn't rewrite it safely, as ${varsPath} writes it: $message (change it by hand)"
              fi
            done
            if [[ $renamed -gt 0 ]]; then
              done_list+=("renamed settings")
              problems=$((problems - renamed))
            fi ;;
          catalog-volumes)
            # One file at a time: rewritten, formatted and re-parsed on a
            # copy, kept only once nixfmt accepts it, it parses, and it has
            # nothing left for catalogMigrate to find.
            rewritten=0
            while IFS= read -r cf; do
              [[ -n "$cf" ]] || continue
              out=$(catalogMigrate "$cf") || continue
              [[ "$(jq -r '.fixable' <<<"$out")" == true ]] || continue
              # nixfmt only formats a file whose name ends in .nix.
              fixFile="''${cf%.nix}.doctor-fix.nix"
              jq -r '.newText' <<<"$out" > "$fixFile"
              if nixfmt "$fixFile" 2>/dev/null \
                && nix-instantiate --parse "$fixFile" >/dev/null 2>&1 \
                && after=$(catalogMigrate "$fixFile") && [[ "$(jq -r '.detected' <<<"$after")" == false ]]; then
                diff -u "$cf" "$fixFile" || true
                mv "$fixFile" "$cf"
                ok "rewrote $cf: native.state/stateMap/noBackup -> volumes"
                rewritten=$((rewritten + 1))
              else
                rm -f "$fixFile"
                echo "  · couldn't rewrite $cf safely: change it by hand (docs/catalog-entries.md)"
              fi
            done < <(catalogFiles)
            if [[ $rewritten -gt 0 ]]; then
              done_list+=("catalog volumes")
              problems=$((problems - rewritten))
            fi ;;
        esac
      done
      if [[ ''${#done_list[@]} -gt 0 ]]; then
        msg="doctor --fix: $(printf '%s, ' "''${done_list[@]}")"
        save "''${msg%, }" "''${paths[@]}" || true
      fi
    fi

    echo
    if [[ $problems == 0 ]]; then
      if [[ $fix == 1 && ''${#fixes[@]} -gt 0 ]]; then echo "No problems left."; else echo "No problems found."; fi
    else
      echo "$problems problem(s) found."
      [[ $fix == 1 || ''${#fixes[@]} == 0 ]] || echo "nixlab doctor --fix makes the fixes marked so."
      exit 1
    fi
  '';
}
