# nixlab secrets <command>: the cluster's Kubernetes Secrets, one
# SOPS-encrypted Secret manifest each in secrets/k8s/<namespace>/<name>.yaml
# (secrets.yaml only holds what the nodes need). You don't edit those files:
#   list                 every value: where it comes from, whether it's set,
#                        which Secrets carry it
#   sync [--yes]         create what's missing: generated values (passwords,
#                        key pairs) by itself, and it asks for the rest (a
#                        Cloudflare token, ...); offers to delete the files of
#                        features you turned off. `init` runs it; run it again
#                        whenever you turn something on.
#   sync --generated-only
#                        only what needs nobody (generated values, defaults),
#                        into Secret files that don't exist yet, encrypted for
#                        .sops.yaml's recipients: no private key needed, no
#                        questions. The render workflow runs it before each
#                        render and commits what it makes
#   set <value> [--generate] [--force]
#                        set one value (asked for, hidden; or read from
#                        stdin when it isn't a terminal), in every Secret
#                        that carries it. A database's password that's
#                        already set: it asks first (--force: doesn't), as
#                        the database keeps the old one
#   get <value>          print one value
#   edit <ns>/<name>     open one Secret in your editor (sops)
#   split-key            give the cluster its own age key (cluster_age_key
#                        in secrets.yaml, a recipient of secrets/k8s/ only),
#                        so it no longer gets the nodes' key, which also
#                        opens secrets.yaml. `init` runs it; twice-run safe
# Values have the names they had in secrets.yaml (pihole_password, ...). What
# exists comes from your config (the render's nixlab.secrets), so a feature
# you turn on shows up here.
{
  pkgs,
  mkTool,
  secretsPath,
  secretsData ? null,
  ...
}:

mkTool {
  name = "secrets";
  runtimeInputs = with pkgs; [
    age
    sops
    yq-go
    jq
    nix
    openssl
    wireguard-tools
    coreutils
    findutils
  ];
  text = ''
    SECRETS=${secretsPath}
    DIR=''${NIXLAB_SECRETS_DIR:-secrets/k8s}
    # Where the list of Secrets comes from (the nixlab repo's tests point it
    # at a test setup).
    FROM=''${NIXLAB_SECRETS_FROM:-.#nixidyEnvs.x86_64-linux.homelab.config.nixlab.secrets}
    export SOPS_AGE_KEY_FILE=''${SOPS_AGE_KEY_FILE:-$HOME/.config/sops/age/keys.txt}
    YES=0

    data=""
    # Built into the tool by mkFlake (your config's Secrets, so it works
    # offline), else evaluated from $FROM.
    BAKED=${
      if secretsData == null then
        ""
      else
        pkgs.writeText "nixlab-secrets.json" (builtins.toJSON secretsData)
    }
    load() {
      [[ -n "$data" ]] && return
      if [[ -n "$BAKED" && -z "''${NIXLAB_SECRETS_FROM:-}" ]]; then data=$(cat "$BAKED")
      else data=$(nix eval --json "$FROM" --apply 's: { inherit (s) declared values; }'); fi
    }
    # Each Secret once (a shared one under its file's name).
    secrets_json() { load; jq -c '.declared | map(select(.keys != [])) | unique_by(.file) | .[]' <<<"$data"; }

    # .sops.yaml (from the template) has the rule for secrets/k8s/.
    need_sops_yaml() { [[ -f .sops.yaml ]] || { echo "No .sops.yaml here: run nixlab init first." >&2; exit 1; }; }

    # A file's path; "@nodes" is secrets.yaml: values only the nodes get
    # (backups.appendOnly's prune key), top-level keys there.
    path_of() { if [[ $1 == @nodes ]]; then echo "$SECRETS"; else echo "$DIR/$1.yaml"; fi; }
    # Where a key's value is in a file (yq), and whether it's there.
    value_of() { if [[ $1 == @nodes ]]; then echo ".[\"$2\"]"; else echo "(.stringData.\"$2\") // (.data.\"$2\" | @base64d)"; fi; }
    has_key() {
      if [[ $1 == @nodes ]]; then [[ -f "$SECRETS" ]] && yq -e "has(\"$2\")" "$SECRETS" >/dev/null 2>&1; return; fi
      [[ -f "$(path_of "$1")" ]] && yq -e "(.stringData // {}) * (.data // {}) | has(\"$2\")" "$(path_of "$1")" >/dev/null 2>&1
    }

    # Decrypted files, in memory only.
    declare -A plain=()
    decrypted() {
      [[ -n "''${plain[$1]:-}" ]] || plain[$1]=$(sops -d "$(path_of "$1")")
      printf '%s' "''${plain[$1]}"
    }
    read_key() { decrypted "$1" | yq -r "$(value_of "$1" "$2")"; }
    # read_key into a variable, every byte kept: $(...) would drop a value's
    # trailing newline, which an SSH or TLS private key needs.
    read_key_into() { # var file key
      local v
      v=$(decrypted "$2" | yq -r "(($(value_of "$2" "$3")) | tostring) + \"x\"")
      printf -v "$1" '%s' "''${v%x}"
    }

    # A new file: the manifest a declared Secret starts from (a shared file,
    # used under other names, says so in its metadata), encrypted from a pipe.
    # $2: the name of a variable holding its stringData (JSON), if any: the
    # values go through pipes only, never a command line.
    create() {
      local s=$1 file manifest data='{}'
      [[ -z "''${2:-}" ]] || data=''${!2}
      file=$(jq -r .file <<<"$s")
      manifest=$(jq -c '{
        apiVersion: "v1", kind: "Secret", type: "Opaque",
        metadata: (if .shared then { name: (.file | split("/") | last), namespace: "nixlab-shared" }
                   else { name: .secretName, namespace: .namespace } end)
      }' <<<"$s")
      mkdir -p "$(dirname "$(path_of "$file")")"
      printf '%s' "$data" | jq -c --argjson m "$manifest" '$m + { stringData: . }' | yq -P -o yaml \
        | sops -e --filename-override "$(path_of "$file")" --input-type yaml --output-type yaml /dev/stdin > "$(path_of "$file").tmp"
      mv "$(path_of "$file").tmp" "$(path_of "$file")"
    }
    write_key() { # file key value
      if [[ $1 == @nodes ]]; then
        sops set "$SECRETS" "[\"$2\"]" "$(jq -Rn --arg v "$3" '$v')"
      else
        sops set "$(path_of "$1")" "[\"stringData\"][\"$2\"]" "$(jq -Rn --arg v "$3" '$v')"
      fi
      unset 'plain[$1]'
    }

    ask() { # name hint -> value on stdout
      local v
      [[ -t 0 ]] || return 1
      printf '  %s: %s\n' "$1" "$2" >&2
      read -r -s -p "    value (hidden; empty to skip): " v </dev/tty; echo >&2
      [[ -n "$v" ]] || return 1
      printf '%s' "$v"
    }

    # The value a name should get, if none exists yet: generated, its
    # default, or asked for.
    declare -A val=()
    fill() {
      local name=$1 src kind
      src=$(jq -c --arg n "$name" '.values[$n].source' <<<"$data")
      kind=$(jq -r 'if .generate then "generate:" + .generate elif .default then "default" else "external" end' <<<"$src")
      case "$kind" in
        generate:hex) val[$name]=$(openssl rand -hex "$(jq -r .length <<<"$src")") ;;
        generate:wireguard)
          # Both halves of the pair at once (from an existing private key,
          # if one is there).
          local priv="" pair f k
          pair=$(jq -r .pair <<<"$src")
          while IFS=$'\t' read -r f k; do
            has_key "$f" "$k" && { priv=$(read_key "$f" "$k"); break; }
          done < <(jq -r --arg p "$pair" '.values | to_entries[] | select(.value.source.pair == $p and .value.source.half == "private") | .value.uses[] | [.file, .key] | @tsv' <<<"$data")
          [[ -n "$priv" ]] || priv=$(wg genkey)
          while IFS=$'\t' read -r n half; do
            if [[ "$half" == private ]]; then val[$n]=$priv; else val[$n]=$(wg pubkey <<<"$priv"); fi
          done < <(jq -r --arg p "$pair" '.values | to_entries[] | select(.value.source.pair == $p) | [.key, .value.source.half] | @tsv' <<<"$data")
          ;;
        default) val[$name]=$(jq -r .default <<<"$src") ;;
        external) if v=$(ask "$name" "$(jq -r .external <<<"$src")"); then val[$name]=$v; fi ;;
      esac
    }

    sync() {
      load; need_sops_yaml
      local s file name missing=()
      # 1. Files that don't exist yet.
      while IFS= read -r s; do
        file=$(jq -r .file <<<"$s")
        [[ -f "$(path_of "$file")" ]] || { create "$s"; echo "  created  $(path_of "$file")"; }
      done < <(secrets_json)
      # 2. Every value: the one a Secret already has wins (and is copied to
      # the Secrets that lack it), else it's filled in.
      while IFS= read -r name; do
        # (A value may be filled in already: the other half of a key pair.)
        while IFS=$'\t' read -r file key; do
          if has_key "$file" "$key"; then read_key_into "val[$name]" "$file" "$key"; break; fi
        done < <(jq -r --arg n "$name" '.values[$n].uses[] | [.file, .key] | @tsv' <<<"$data")
        [[ -n "''${val[$name]+x}" ]] || fill "$name"
        if [[ -z "''${val[$name]+x}" ]]; then missing+=("$name"); continue; fi
        while IFS=$'\t' read -r file key; do
          has_key "$file" "$key" || { write_key "$file" "$key" "''${val[$name]}"; echo "  set      $name in $(path_of "$file")"; }
        done < <(jq -r --arg n "$name" '.values[$n].uses[] | [.file, .key] | @tsv' <<<"$data")
      done < <(jq -r '.values | keys[]' <<<"$data")
      # 3. Files nothing needs any more (a feature turned off).
      local wanted; wanted=$(secrets_json | jq -r '.file' | sort -u)
      if [[ -d "$DIR" ]]; then
        while IFS= read -r f; do
          rel=''${f#"$DIR/"}; rel=''${rel%.yaml}
          grep -qxF "$rel" <<<"$wanted" && continue
          if [[ $YES == 1 ]]; then rm "$f"; echo "  deleted  $f (nothing needs it)"
          elif [[ -t 0 ]]; then
            read -r -p "  $f: nothing needs it any more. Delete it? [y/N] " a </dev/tty
            [[ "$a" == [yY]* ]] && { rm "$f"; echo "  deleted  $f"; }
          else echo "  unused   $f (delete it, or run: nixlab secrets sync --yes)"; fi
        done < <(find "$DIR" -name '*.yaml' | sort)
      fi
      if [[ ''${#missing[@]} -gt 0 ]]; then
        echo; echo "Still missing (the cluster can't use these Secrets until they're set):"
        for name in "''${missing[@]}"; do
          printf '  %-32s %s\n      nixlab secrets set %s\n' "$name" "$(jq -r --arg n "$name" '.values[$n].source.external' <<<"$data")" "$name"
        done
      fi
    }

    # sync --generated-only: what needs nobody (generated values, defaults),
    # with no private key and no questions, so CI can run it (the render
    # workflow, before each render). Only into files that don't exist yet,
    # each made whole and encrypted for .sops.yaml's recipients (public
    # keys): adding to a file that exists, or copying a value already set in
    # another Secret, needs a key that opens it. Those, and the values from
    # elsewhere, are listed for `sync` and `set` on your workstation. It never
    # prints a value; they go through pipes only.
    sync_generated() {
      load; need_sops_yaml
      if [[ ! -d "$DIR" ]]; then echo "No $DIR yet (run nixlab init first): nothing generated."; return; fi
      umask 077
      local name kind file key cur pairs present m
      local -A new=() made=()
      local needs_key=() external=()
      while IFS= read -r name; do
        local missing=()
        while IFS=$'\t' read -r file key; do
          has_key "$file" "$key" || missing+=("$file"$'\t'"$key")
        done < <(jq -r --arg n "$name" '.values[$n].uses[] | select(.file != "@nodes") | [.file, .key] | @tsv' <<<"$data")
        [[ ''${#missing[@]} -gt 0 ]] || continue
        kind=$(jq -r --arg n "$name" '.values[$n].source | if .generate or .default then "auto" else "external" end' <<<"$data")
        if [[ $kind == external ]]; then external+=("$name"); continue; fi
        # Set anywhere already (or the other half of its key pair): only a
        # key that opens it can copy it.
        pairs=$(jq -r --arg n "$name" '.values as $v | ($v[$n].source.pair // null) as $p
          | [$n] + (if $p then [$v | to_entries[] | select(.value.source.pair == $p) | .key] else [] end)
          | unique[] as $m | $v[$m].uses[] | select(.file != "@nodes") | [.file, .key] | @tsv' <<<"$data")
        present=0
        while IFS=$'\t' read -r file key; do
          [[ -n "$file" ]] && has_key "$file" "$key" && present=1
        done <<<"$pairs"
        if [[ $present == 1 ]]; then needs_key+=("$name"); continue; fi
        [[ -n "''${val[$name]+x}" ]] || fill "$name"
        for m in "''${missing[@]}"; do
          file=''${m%%$'\t'*}; key=''${m#*$'\t'}
          if [[ -f "$(path_of "$file")" ]]; then
            [[ " ''${needs_key[*]} " == *" $name "* ]] || needs_key+=("$name")
            continue
          fi
          cur=''${new[$file]:-}; [[ -n "$cur" ]] || cur='{}'
          new[$file]=$({ printf '%s' "$cur"; printf '%s' "''${val[$name]}" | jq -Rs --arg k "$key" '{ ($k): . }'; } | jq -cs add)
          made[$file]="''${made[$file]:-}''${made[$file]:+, }$name"
        done
      done < <(jq -r '.values | keys[]' <<<"$data")
      for file in "''${!new[@]}"; do
        create "$(secrets_json | jq -c --arg f "$file" 'select(.file == $f)')" "new[$file]"
        echo "  generated  $(path_of "$file"): ''${made[$file]}"
      done
      [[ ''${#new[@]} -gt 0 ]] || echo "  nothing to generate"
      if [[ ''${#needs_key[@]} -gt 0 ]]; then
        echo; echo "Generated values only your key can add (run nixlab secrets sync on your workstation):"
        for name in "''${needs_key[@]}"; do
          printf '  %-32s in%s\n' "$name" "$(jq -r --arg n "$name" '.values[$n].uses[] | select(.file != "@nodes") | " " + .file' <<<"$data" | tr -d '\n')"
        done
      fi
      if [[ ''${#external[@]} -gt 0 ]]; then
        echo; echo "Values from elsewhere, still missing (the cluster can't use these Secrets until they're set):"
        for name in "''${external[@]}"; do
          printf '  %-32s %s\n      nixlab secrets set %s\n' "$name" "$(jq -r --arg n "$name" '.values[$n].source.external' <<<"$data")" "$name"
        done
      fi
      return 0
    }

    # The cluster's own age key (docs/secrets.md, "The cluster's key"): in
    # secrets.yaml as cluster_age_key, and a recipient of the secrets/k8s/
    # rule only. The master hands it to Argo CD or Flux instead of the nodes'
    # key, which also opens secrets.yaml. The nodes' key stays a recipient of
    # secrets/k8s/ (the nodes are trusted with everything, and the cluster
    # keeps decrypting while the master still hands out the old key).
    K8S_RULE='secrets/k8s/.*\.yaml$'
    split_key_manual() {
      cat >&2 <<EOF
    .sops.yaml has a shape split-key doesn't know ($1). By hand:
      1. A key, into secrets.yaml (it never touches the disk unencrypted):
           key=\$(age-keygen 2>/dev/null)
           sops set $SECRETS '["cluster_age_key"]' "\$(jq -Rs . <<<"\$key")"
           age-keygen -y <<<"\$key"      # its public key
      2. In .sops.yaml, add that public key to the age recipients of the rule
         for secrets/k8s/ files, and NOT to the one for $SECRETS.
      3. For each file in $DIR: sops updatekeys -y <file>
      4. Commit and push .sops.yaml, $SECRETS and $DIR; deploy the master.
    EOF
      exit 1
    }
    # opens_with <keyfile> <file>: that key alone decrypts the file (sops
    # would also try ~/.config/sops/age/keys.txt and SSH keys: hidden here).
    opens_with() { env -u SOPS_AGE_KEY -u SOPS_AGE_KEY_CMD -u SOPS_AGE_SSH_PRIVATE_KEY_FILE HOME="$tmp/nohome" XDG_CONFIG_HOME="$tmp/nohome" SOPS_AGE_KEY_FILE="$1" sops -d "$2" >/dev/null 2>&1; }
    split_key() {
      [[ -f "$SECRETS" ]] || { echo "No $SECRETS here: run nixlab init first." >&2; exit 1; }
      need_sops_yaml
      # What it knows: one rule with that path_regex, the first to match
      # secrets/k8s/ files, with one key group whose age recipients are a
      # list; keys (the anchors), if any, a list.
      local rules
      rules=$(yq -o json 'explode(.) | .creation_rules' .sops.yaml)
      [[ "$(jq --arg r "$K8S_RULE" 'map(select(.path_regex == $r)) | length' <<<"$rules")" == 1 ]] \
        || split_key_manual "not exactly one rule for $K8S_RULE"
      # (A rule without path_regex matches every file.)
      [[ "$(jq -r '[.[] | (.path_regex // "") as $r | select("secrets/k8s/ns/name.yaml" | test($r))][0].path_regex // ""' <<<"$rules")" == "$K8S_RULE" ]] \
        || split_key_manual "another rule matches secrets/k8s/ files first"
      jq -e --arg r "$K8S_RULE" '.[] | select(.path_regex == $r) | (.key_groups | length) == 1 and (.key_groups[0].age | type) == "array" and (has("age") | not)' <<<"$rules" >/dev/null \
        || split_key_manual "the secrets/k8s/ rule needs key_groups with one age list"
      [[ "$(yq '.keys | tag' .sops.yaml)" == '!!seq' || "$(yq '.keys | tag' .sops.yaml)" == '!!null' ]] \
        || split_key_manual "keys isn't a list"

      sops -d "$SECRETS" >/dev/null || { echo "Your age key ($SOPS_AGE_KEY_FILE) doesn't decrypt $SECRETS." >&2; exit 1; }
      tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT; chmod 700 "$tmp"; mkdir "$tmp/nohome"
      local changed=0
      # 1. The key, in secrets.yaml.
      if sops -d --extract '["cluster_age_key"]' "$SECRETS" > "$tmp/cluster" 2>/dev/null; then
        echo "  $SECRETS already has cluster_age_key"
      else
        age-keygen 2>/dev/null > "$tmp/cluster"
        sops set "$SECRETS" '["cluster_age_key"]' "$(jq -Rs . < "$tmp/cluster")"
        echo "  added    cluster_age_key to $SECRETS"; changed=1
      fi
      local pub
      pub=$(age-keygen -y "$tmp/cluster")
      # 2. Its recipient, in the secrets/k8s/ rule (only there).
      if jq -e --arg r "$K8S_RULE" --arg p "$pub" '.[] | select(.path_regex == $r) | .key_groups[0].age | index($p)' <<<"$rules" >/dev/null; then
        echo "  .sops.yaml already encrypts secrets/k8s/ for it ($pub)"
      else
        local add='(.creation_rules[] | select(.path_regex == strenv(K8S_RULE)) | .key_groups[0].age) += [strenv(PUB)]'
        if [[ "$(yq '.keys | tag' .sops.yaml)" == '!!seq' ]] && [[ "$(yq '.keys[] | select(anchor == "cluster") | anchor' .sops.yaml)" == "" ]]; then
          # Next to the other keys, by name (an anchor), as the template does.
          add='.keys += [strenv(PUB)] | .keys[-1] anchor = "cluster" | '"$add"' | (.creation_rules[] | select(.path_regex == strenv(K8S_RULE)) | .key_groups[0].age[-1]) alias = "cluster"'
        fi
        K8S_RULE=$K8S_RULE PUB=$pub yq -i "$add" .sops.yaml
        echo "  added    the cluster's key to the secrets/k8s/ rule in .sops.yaml ($pub)"; changed=1
      fi
      # 3. Every Secret, encrypted for it too.
      local f n=0
      if [[ -d "$DIR" ]]; then
        while IFS= read -r -d "" f; do
          opens_with "$tmp/cluster" "$f" && continue
          if ! err=$(sops updatekeys -y "$f" 2>&1 >/dev/null); then
            echo "Couldn't re-encrypt $f for the cluster's key: $err" >&2
            echo "Fix it, then run split-key again." >&2
            exit 1
          fi
          opens_with "$tmp/cluster" "$f" || { echo "$f still doesn't open with the cluster's key (does .sops.yaml's secrets/k8s/ rule match it?)." >&2; exit 1; }
          echo "  re-encrypted $f"; n=$((n + 1))
        done < <(find "$DIR" -name '*.yaml' -print0 | sort -z)
      fi
      # The point of it all: the cluster's key doesn't open secrets.yaml.
      if opens_with "$tmp/cluster" "$SECRETS"; then
        echo "$SECRETS opens with the cluster's key: take $pub out of .sops.yaml's rule for it, then: sops updatekeys -y $SECRETS" >&2
        exit 1
      fi
      if [[ $n == 0 && $changed == 0 ]]; then
        echo "  nothing to do: the cluster has its own key"
        return
      fi
      [[ $QUIET == 0 ]] || return 0
      cat <<EOF

    Done: the cluster has its own age key, which opens $DIR and not $SECRETS.
    Next:
      git add .sops.yaml $SECRETS $DIR && git commit -m "The cluster gets its own age key" && git push
    Then deploy the master(s) (nixlab deploy, or wait for comin): the master
    puts the new key into the cluster (the Secret sops-age of Argo CD or Flux)
    instead of the nodes' key. $n Secret file(s) were re-encrypted, so the
    apps that use them may restart once (their secrets-hash annotation
    changes): expected. Until the master is deployed the cluster keeps
    decrypting with the old key, which still opens $DIR.
    EOF
    }

    FORCE=0 GENERATE=0 QUIET=0 GENERATED_ONLY=0
    for a in "$@"; do
      case "$a" in
        --yes) YES=1 ;;
        --generated-only) GENERATED_ONLY=1 ;;
        --quiet) QUIET=1 ;;
        --force) FORCE=1 ;;
        --generate) GENERATE=1 ;;
      esac
    done
    cmd=''${1:-}
    case "$cmd" in
      list)
        load
        printf '%-32s %-12s %-8s %s\n' VALUE SOURCE STATE "SECRETS (secrets/k8s/...)"
        while IFS= read -r name; do
          src=$(jq -r --arg n "$name" '.values[$n].source | if .generate then "generated" elif .default then "default" else "external" end' <<<"$data")
          state=set files=""
          while IFS=$'\t' read -r file key; do
            has_key "$file" "$key" || state=MISSING
            if [[ $file == @nodes ]]; then files="$files ($SECRETS: the nodes only)"; else files="$files $file"; fi
          done < <(jq -r --arg n "$name" '.values[$n].uses[] | [.file, .key] | @tsv' <<<"$data")
          printf '%-32s %-12s %-8s%s\n' "$name" "$src" "$state" "$files"
        done < <(jq -r '.values | keys[]' <<<"$data")
        ;;

      sync) if [[ $GENERATED_ONLY == 1 ]]; then sync_generated; else sync; fi ;;

      set)
        name=''${2:?usage: nixlab secrets set <value> [--generate] [--force]}
        load; need_sops_yaml
        jq -e --arg n "$name" '.values | has($n)' <<<"$data" >/dev/null \
          || { echo "No Secret uses a value called $name (see: nixlab secrets list)." >&2; exit 1; }
        # A database's password, already set: the database keeps the one it
        # was created with, so a new one here locks its clients out until
        # it's changed there too.
        db=$(jq -r --arg n "$name" '.values[$n].source.database // empty' <<<"$data")
        if [[ -n "$db" && $FORCE == 0 ]]; then
          set=0
          while IFS=$'\t' read -r file key; do has_key "$file" "$key" && set=1; done \
            < <(jq -r --arg n "$name" '.values[$n].uses[] | [.file, .key] | @tsv' <<<"$data")
          if [[ $set == 1 ]]; then
            {
              echo "$name is a database's password. The database keeps the password it was"
              echo "created with: a new one here only changes what its apps log in with, so"
              echo "they can't any more. Change it in the database as well, e.g.:"
              echo "  $db"
              echo "(nixlab secrets get $name prints the new one once it's set.)"
            } >&2
            if [[ -t 0 ]]; then
              read -r -p "Replace it anyway? [y/N] " a </dev/tty
              [[ "$a" == [yY]* ]] || { echo "Nothing set." >&2; exit 1; }
            else
              echo "Nothing set: run it again with --force to replace it." >&2
              exit 1
            fi
          fi
        fi
        if [[ $GENERATE == 1 ]]; then fill "$name"
        elif [[ ! -t 0 ]]; then
          # Not a terminal (a script, a pipe): the value is stdin. Several
          # lines (a private key, a certificate) are kept byte for byte, their
          # final newline included (keys don't load without it); one line
          # (echo password | ...) without its newline.
          raw=$(cat; printf x); raw=''${raw%x}; one=''${raw%$'\n'}
          if [[ $one == *$'\n'* ]]; then v=$raw; else v=$one; fi
          [[ -n "$v" ]] || { echo "Nothing set: stdin was empty." >&2; exit 1; }; val[$name]=$v
        else v=$(ask "$name" "$(jq -r --arg n "$name" '.values[$n].source | .external // .default // "generated"' <<<"$data")") || { echo "Nothing set." >&2; exit 1; }; val[$name]=$v
        fi
        [[ -n "''${val[$name]+x}" ]] || { echo "Nothing set." >&2; exit 1; }
        while IFS=$'\t' read -r file key; do
          [[ -f "$(path_of "$file")" || $file == @nodes ]] || create "$(secrets_json | jq -c --arg f "$file" 'select(.file == $f)')"
          write_key "$file" "$key" "''${val[$name]}"; echo "  set $name in $(path_of "$file")"
        done < <(jq -r --arg n "$name" '.values[$n].uses[] | [.file, .key] | @tsv' <<<"$data")
        ;;

      get)
        name=''${2:?usage: nixlab secrets get <value>}
        load
        while IFS=$'\t' read -r file key; do
          if has_key "$file" "$key"; then read_key "$file" "$key"; echo; exit 0; fi
        done < <(jq -r --arg n "$name" '.values[$n].uses[]? | [.file, .key] | @tsv' <<<"$data")
        echo "$name isn't set (nixlab secrets set $name)." >&2; exit 1
        ;;

      edit)
        file=''${2:?usage: nixlab secrets edit <namespace>/<name>}
        file=''${file%.yaml}; file=''${file#"$DIR/"}
        [[ -f "$(path_of "$file")" ]] || { echo "$(path_of "$file") doesn't exist; nixlab secrets sync creates it." >&2; exit 1; }
        exec sops edit "$(path_of "$file")"
        ;;

      split-key) split_key ;;

      *)
        echo "usage: nixlab secrets list | sync [--yes | --generated-only] | set <value> [--generate] [--force] | get <value> | edit <ns>/<name> | split-key" >&2
        exit 2
        ;;
    esac
  '';
}
