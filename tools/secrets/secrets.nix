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
#   add-recipient <age public key or age-plugin-yubikey recipient>
#                        a second (or further) way to decrypt secrets.yaml
#                        and secrets/k8s/: added to every rule in .sops.yaml
#                        and rekeyed into every secret (sops updatekeys, as
#                        `rekey` does), so either key decrypts. Doesn't touch
#                        the nodes or the cluster's own key (split-key's):
#                        those still work exactly as they did. Whoever
#                        decrypts with an age-plugin-yubikey recipient needs
#                        age-plugin-yubikey on their PATH (docs/secrets.md).
#   remove-recipient <age public key>
#                        the opposite: out of .sops.yaml, and rekeyed out of
#                        every secret, so it no longer decrypts anything.
#                        Refuses to remove the key you're running it with, or
#                        the last one left for a file.
#   backup-key [--force-stdout]
#                        the lab's age key, as text and a QR code, to the
#                        terminal only (never a file or a log): store it
#                        offline, then confirm you did (recorded as a
#                        timestamp next to the key, never the key itself).
#                        `start` offers this once, right after making the
#                        key; run it again any time.
# Values have the names they had in secrets.yaml (pihole_password, ...). What
# exists comes from your config (the render's nixlab.secrets), so a feature
# you turn on shows up here.
#
# The nodes' secrets too (secrets.yaml's top-level keys: the k3s token, your
# login password, the UPS and NAS passwords, the Tailscale key, ...), with
# the same commands: which exist comes from your nodes' config, each
# sops.secrets entry for secrets.yaml (tools/nodes/node-secrets.nix). list shows
# them (set or missing, never a value), set/get work on one, sync generates
# the missing ones that can be (random tokens and passwords). A change to
# secrets.yaml is committed and pushed (--no-commit: not); the nodes get it
# at their next upgrade (--apply: nixlab upgrade, now).
{
  pkgs,
  lib,
  vars,
  mkTool,
  saveHelpers,
  library,
  secretsPath,
  secretsData ? null,
  # nixlab upgrade, for --apply (none in nixlab's own repository).
  upgradeTool ? null,
  # What a node's sops.secrets entry for secrets.yaml looks like
  # (tools/nodes/node-secrets.nix, built once by tools/default.nix).
  nodeSecrets,
  ...
}:

let
  nodeInfo = pkgs.writeText "nixlab-node-secrets.json" (
    builtins.toJSON {
      inherit (nodeSecrets)
        extra
        kinds
        prefixes
        clusterSshKey
        ;
    }
  );
in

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
    git
    mkpasswd
    openssh
    qrencode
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
    need_sops_yaml() { [[ -f .sops.yaml ]] || { echo "No .sops.yaml here: run nixlab doctor --fix first." >&2; exit 1; }; }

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
      if [[ ! -d "$DIR" ]]; then echo "No $DIR yet (run nixlab doctor --fix first): nothing generated."; return; fi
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
      [[ -f "$SECRETS" ]] || { echo "No $SECRETS here: run nixlab doctor --fix first." >&2; exit 1; }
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

      sops -d "$SECRETS" >/dev/null || { echo "Your age key ($SOPS_AGE_KEY_FILE) doesn't decrypt $SECRETS: point SOPS_AGE_KEY_FILE at the one that does (nixlab doctor checks it)." >&2; exit 1; }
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
    Then deploy the master(s) (nixlab upgrade, or wait for the next upgrade): the master
    puts the new key into the cluster (the Secret sops-age of Argo CD or Flux)
    instead of the nodes' key. $n Secret file(s) were re-encrypted, so the
    apps that use them may restart once (their secrets-hash annotation
    changes): expected. Until the master is deployed the cluster keeps
    decrypting with the old key, which still opens $DIR.
    EOF
    }

    # --- a second recipient: add-recipient, remove-recipient, backup-key ----
    # add-recipient/remove-recipient: another way to decrypt secrets.yaml and
    # secrets/k8s/, so losing the lab's own age key doesn't lose them for
    # good (docs/secrets.md: "Don't lose your key"). Unlike split-key and
    # rekey, this never touches a node: the nodes keep the key they always
    # had, and the cluster keeps its own (split-key's); a recipient here is
    # an extra way IN, for you.
    RECIPIENT_RE='^age1[0-9a-z]+$'
    recipient_manual() {
      cat >&2 <<EOF
    .sops.yaml has a shape $1 doesn't know ($2). By hand, for each creation rule:
      1. Add or remove the recipient in its key_groups[].age list (or its
         age: string if it has one instead).
      2. For every file the rule matches: sops updatekeys -y <file>
      3. Commit and push .sops.yaml, $SECRETS and $DIR.
    EOF
      exit 1
    }
    # Every rule is one key_groups with an age list, or a plain age: string
    # (nothing split-key or add-recipient don't already know how to read).
    recipient_shape_ok() { jq -e '
        [.[] | (
          if has("key_groups") then (.key_groups | length) == 1 and ((.key_groups[0].age // []) | type) == "array"
          elif has("age") then (.age | type) == "string"
          else true end
        )] | all
      ' >/dev/null; }
    # Every secret nixlab manages: $SECRETS (the nodes') and every file
    # under $DIR (the cluster's), one per line.
    every_secret_file() {
      [[ -f "$SECRETS" ]] && printf '%s\n' "$SECRETS"
      [[ -d "$DIR" ]] && find "$DIR" -name '*.yaml' | sort
      return 0
    }
    rekey_every_secret() {
      local f n=0
      while IFS= read -r f; do
        [[ -n "$f" ]] || continue
        if ! err=$(sops updatekeys -y "$f" 2>&1 >/dev/null); then
          echo "Couldn't re-encrypt $f for .sops.yaml's recipients: $err" >&2
          echo "Fix it, then run this again (twice-run safe)." >&2
          exit 1
        fi
        n=$((n + 1))
      done < <(every_secret_file)
      echo "$n"
    }
    add_recipient() {
      local pub=''${1:?usage: nixlab secrets add-recipient <age public key or age-plugin-yubikey recipient>}
      need_sops_yaml
      [[ $pub =~ $RECIPIENT_RE ]] || { echo "Not an age recipient (age1..., or an age-plugin-yubikey one, age1yubikey1...): $pub" >&2; exit 1; }
      save_check .sops.yaml "$SECRETS" "$DIR"
      if grep -qF "$pub" .sops.yaml; then
        echo "  .sops.yaml already has $pub"
      else
        sops -d "$SECRETS" >/dev/null 2>&1 || { echo "Your age key ($SOPS_AGE_KEY_FILE) doesn't decrypt $SECRETS: point SOPS_AGE_KEY_FILE at the one that does." >&2; exit 1; }
        local rules; rules=$(yq -o json 'explode(.) | .creation_rules' .sops.yaml)
        recipient_shape_ok <<<"$rules" || recipient_manual add-recipient "a rule with more than one key group, or something other than age"
        PUB=$pub yq -i '
          (.creation_rules[] | select(.key_groups != null) | .key_groups[0].age) += [strenv(PUB)]
          | (.creation_rules[] | select(.key_groups == null) | select(.age != null) | .age) |=
              (if . == "" then strenv(PUB) else . + "," + strenv(PUB) end)
        ' .sops.yaml
        echo "  added $pub to every rule in .sops.yaml"
      fi
      local n; n=$(rekey_every_secret)
      echo
      echo "Done: $n secret(s) re-encrypted. Either age key now decrypts $SECRETS and $DIR."
      [[ $pub != age1yubikey1* ]] || echo "age-plugin-yubikey must be on PATH wherever that key decrypts (docs/secrets.md)."
      save "secrets: add a recipient" .sops.yaml "$SECRETS" "$DIR"
    }
    remove_recipient() {
      local pub=''${1:?usage: nixlab secrets remove-recipient <age public key>}
      need_sops_yaml
      local mine; mine=$(age-keygen -y "$SOPS_AGE_KEY_FILE" 2>/dev/null || true)
      [[ "$pub" != "$mine" ]] || { echo "That's the key you're running this with: point SOPS_AGE_KEY_FILE at a different one first, or this would lock you out." >&2; exit 1; }
      local cluster_pub; cluster_pub=$(sops -d --extract '["cluster_age_key"]' "$SECRETS" 2>/dev/null | age-keygen -y 2>/dev/null || true)
      [[ "$pub" != "''${cluster_pub:-__none__}" ]] || { echo "That's the cluster's own key (nixlab secrets split-key made it): leave it, or give the cluster a new one with split-key again by hand." >&2; exit 1; }
      grep -qF "$pub" .sops.yaml || { echo "  .sops.yaml doesn't have $pub"; return 0; }
      save_check .sops.yaml "$SECRETS" "$DIR"
      local rules; rules=$(yq -o json 'explode(.) | .creation_rules' .sops.yaml)
      recipient_shape_ok <<<"$rules" || recipient_manual remove-recipient "a rule with more than one key group, or something other than age"
      jq -e --arg p "$pub" '
        all(.[]; (if has("key_groups") then .key_groups[0].age else (.age // "" | split(",")) end) as $r
          | ($r | index($p)) == null or ($r | length) > 1)
      ' <<<"$rules" >/dev/null \
        || { echo "Removing $pub would leave a rule with no recipient left: add another first (nixlab secrets add-recipient)." >&2; exit 1; }
      PUB=$pub yq -i '
        (.creation_rules[] | select(.key_groups != null) | .key_groups[0].age) |= [.[] | select(. != strenv(PUB))]
        | (.creation_rules[] | select(.key_groups == null) | select(.age != null) | .age) |=
            ((. | split(",")) | map(select(. != strenv(PUB))) | join(","))
      ' .sops.yaml
      local n; n=$(rekey_every_secret)
      echo "  removed $pub from .sops.yaml"
      echo
      echo "Done: $n secret(s) re-encrypted. $pub no longer decrypts $SECRETS or $DIR."
      save "secrets: remove a recipient" .sops.yaml "$SECRETS" "$DIR"
    }
    # The lab's age key, as text and a QR code, to the terminal only: never
    # a file or a log (--force-stdout, for scripts that know what they're
    # doing, is the only way around that). The confirmation it asks for is
    # recorded as a timestamp next to the key file, never the key.
    backup_key() {
      local force=0 a
      for a in "$@"; do [[ "$a" != --force-stdout ]] || force=1; done
      [[ -r "$SOPS_AGE_KEY_FILE" ]] || { echo "No age key at $SOPS_AGE_KEY_FILE." >&2; exit 1; }
      if [[ ! -t 1 && $force == 0 ]]; then
        echo "Refusing: stdout isn't a terminal, so this would put your age key into a file or a log. Run it in a terminal; --force-stdout only if you understand that and still want it printed." >&2
        exit 1
      fi
      local key pub
      key=$(cat "$SOPS_AGE_KEY_FILE")
      pub=$(age-keygen -y "$SOPS_AGE_KEY_FILE" 2>/dev/null)
      cat <<EOF2

    ==> Your lab's age key. Without it, and without a second recipient
        (nixlab secrets add-recipient), secrets.yaml and its backups can't
        be decrypted ever again (docs/secrets.md: "Don't lose your key").
        Store this OFFLINE, away from this machine: on paper, or scanned
        to something that never touches this network. Never a cloud
        photo backup.

        public key: $pub

    $key
    EOF2
      qrencode -t ansiutf8 <<<"$key"
      echo
      if [[ -t 0 ]]; then read -r -p "Stored it offline? Type 'yes' to confirm: " a </dev/tty
      else read -r a; fi
      [[ "''${a:-}" == yes ]] || { echo "Not confirmed: nothing recorded. Run it again once you have." >&2; exit 1; }
      printf 'confirmed: %s\n' "$(date -Is)" > "$SOPS_AGE_KEY_FILE.backup-confirmed"
      echo "Recorded that you confirmed it (never the key itself): $SOPS_AGE_KEY_FILE.backup-confirmed"
    }

    # --- the nodes' secrets: secrets.yaml's top-level keys -------------------
    # Which exist: what the nodes' config declares for secrets.yaml (sops-nix),
    # read with nix eval when a command needs it (a few seconds a node), and
    # what the tools read there (the disk passphrase); minus the values the
    # cluster's side keeps there (@nodes above). NIXLAB_NODE_SECRETS_JSON: a
    # file with what that eval returns (the tests').
    ${saveHelpers}
    NODE_INFO=${nodeInfo}
    NODES_FROM=''${NIXLAB_NODES_FROM:-.#nixosConfigurations}
    NODE_APPLY=${lib.escapeShellArg nodeSecrets.apply}
    UPGRADE=''${NIXLAB_UPGRADE:-${
      lib.optionalString (upgradeTool != null) "${upgradeTool}/bin/nixlab-upgrade"
    }}
    nodes="" nodes_err=""
    load_nodes() {
      [[ -n "$nodes" ]] && return 0
      local raw err
      if [[ -n "''${NIXLAB_NODE_SECRETS_JSON:-}" ]]; then raw=$(cat "$NIXLAB_NODE_SECRETS_JSON")
      else
        echo "(reading your nodes' config for the secrets they use...)" >&2
        err=$(mktemp)
        if ! raw=$(nix eval --json "$NODES_FROM" --apply "$NODE_APPLY" 2>"$err"); then
          nodes_err=$(grep -v '^warning:' "$err" | tail -n 1 || true); rm -f "$err"
          return 1
        fi
        rm -f "$err"
      fi
      load
      nodes=$(jq -c --slurpfile info "$NODE_INFO" \
        --argjson k8s "$(jq -c '[.values[].uses[] | select(.file == "@nodes") | .key]' <<<"$data")" '
        [ to_entries[] | .key as $n | .value.default as $d
          | .value.secrets | to_entries[] | select($d != "" and .value.file == $d) | { key: .value.key, node: $n } ]
        | group_by(.key) | map({ key: .[0].key, value: (map(.node) | unique) }) | from_entries
        | reduce ($info[0].extra | to_entries[]) as $e (.; .[$e.key] = ((.[$e.key] // []) + $e.value))
        | with_entries(select(.key as $k | any($k8s[]; . == $k) | not))' <<<"$raw")
    }
    is_node_secret() { load_nodes && jq -e --arg k "$1" 'has($k)' <<<"$nodes" >/dev/null; }
    # How one is made (tools/node-secrets.nix): by its name, else its prefix.
    node_kind() {
      jq -c --arg k "$1" '.kinds[$k] // ([.prefixes | to_entries[] | select(.key as $p | $k | startswith($p)) | .value][0])
        // { about: "declared by your config (sops.secrets): nixlab secrets set \($k)" }' "$NODE_INFO"
    }
    # (Keys are in the clear in a SOPS file: no key needed to see which are set.)
    node_has() { [[ -f "$SECRETS" ]] && yq -e "has(\"$1\")" "$SECRETS" >/dev/null 2>&1; }
    # node_write <name> <variable>: the value through pipes, never a command line.
    node_write() { printf '%s' "''${!2}" | jq -Rs . | sops set --value-stdin "$SECRETS" "[\"$1\"]"; }

    # After a change: what the nodes do with it, or nixlab upgrade (--apply).
    node_next() {
      local who
      who=$(jq -r '[$ARGS.positional[] as $k | .[$k][]? | select(startswith("(") | not)] | unique | join(", ")' --args "$@" <<<"$nodes")
      if [[ -z "$who" ]]; then
        echo "Nothing to deploy: the tools read it from $SECRETS when they need it."
      elif [[ $no_commit == 1 ]] || ! { git rev-parse -q --verify '@{u}' >/dev/null 2>&1 && [[ "$(git rev-parse HEAD)" == "$(git rev-parse '@{u}')" ]]; }; then
        echo "Once it's pushed, the nodes that use it ($who) get it at their next upgrade (nightly), or now: nixlab upgrade"
      elif [[ $APPLY == 1 && -n "$UPGRADE" ]]; then
        echo "The nodes that use it ($who) get it now: nixlab upgrade"
        "$UPGRADE"
      else
        echo "The nodes that use it ($who) get it at their next upgrade (nightly), or now: nixlab upgrade (or this again with --apply)"
      fi
    }

    list_nodes() {
      echo
      if ! load_nodes; then
        echo "The nodes' secrets ($SECRETS): couldn't read your nodes' config ($nodes_err)."
        return 0
      fi
      local name kind src state
      printf '%-32s %-12s %-8s %s\n' "NODE SECRET ($SECRETS)" SOURCE STATE NODES
      while IFS= read -r name; do
        kind=$(node_kind "$name")
        src=$(jq -r 'if .generate then "generated" elif .hash then "hashed" elif .refuse then "split-key" else "external" end' <<<"$kind")
        if node_has "$name"; then state="set"; else state="MISSING"; fi
        printf '%-32s %-12s %-8s %s\n' "$name" "$src" "$state" "$(jq -r --arg k "$name" '.[$k] | join(" ")' <<<"$nodes")"
      done < <(jq -r 'keys[]' <<<"$nodes")
      # What's there that nothing declares (a feature turned off): kept, as
      # a value can't come back. (VPN users' private keys: add-wg-user's.)
      if [[ -f "$SECRETS" ]]; then
        local others
        others=$(yq -o json 'keys' "$SECRETS" | jq -r --argjson n "$nodes" \
          --argjson k8s "$(jq -c '[.values[].uses[] | select(.file == "@nodes") | .key]' <<<"$data")" \
          '[.[] | . as $k | select($k != "sops" and ($n | has($k) | not) and (any($k8s[]; . == $k) | not) and ($k | endswith("_wg_private_key") | not))] | join(", ")')
        [[ -z "$others" ]] || echo "Also in $SECRETS, used by nothing your config declares: $others"
      fi
    }

    sync_nodes() {
      [[ $NO_NODES == 0 ]] || return 0
      if ! load_nodes; then
        echo; echo "The nodes' secrets: couldn't read your nodes' config ($nodes_err), so they're left as they are."
        return 0
      fi
      [[ -f "$SECRETS" ]] || { echo; echo "No $SECRETS yet (nixlab doctor --fix makes it): the nodes' secrets are left for it."; return 0; }
      local name gen v generated=() missing=()
      while IFS= read -r name; do
        node_has "$name" && continue
        gen=$(node_kind "$name" | jq -r '.generate // empty')
        if [[ -n "$gen" ]]; then
          v=$(openssl rand -hex "$gen")
          node_write "$name" v
          echo "  set      $name in $SECRETS (generated)"
          generated+=("$name")
        else missing+=("$name"); fi
      done < <(jq -r 'keys[]' <<<"$nodes")
      if [[ ''${#generated[@]} -gt 0 ]]; then
        save "Node secrets: generate ''${generated[*]}" "$SECRETS" || return 1
        node_next "''${generated[@]}"
      fi
      if [[ ''${#missing[@]} -gt 0 ]]; then
        echo; echo "The nodes' secrets still missing (the nodes that use them can't until they're set):"
        for name in "''${missing[@]}"; do
          printf '  %-32s %s\n      nixlab secrets set %s\n' "$name" "$(node_kind "$name" | jq -r .about)" "$name"
        done
      fi
      return 0
    }

    node_set() {
      local name=$1 kind refuse guard gen v v2 raw one want pub
      [[ -f "$SECRETS" ]] || { echo "No $SECRETS here: run nixlab doctor --fix first." >&2; exit 1; }
      kind=$(node_kind "$name")
      refuse=$(jq -r '.refuse // empty' <<<"$kind")
      [[ -z "$refuse" ]] || { echo "$refuse" >&2; exit 1; }
      # Already set, and something holds on to the old one: ask first.
      guard=$(jq -r '.guard // empty' <<<"$kind")
      if [[ -n "$guard" && $FORCE == 0 ]] && node_has "$name"; then
        echo "$name is already set. $guard" >&2
        if [[ -t 0 ]]; then
          read -r -p "Replace it anyway? [y/N] " a </dev/tty
          [[ "$a" == [yY]* ]] || { echo "Nothing set." >&2; exit 1; }
        else
          echo "Nothing set: run it again with --force to replace it." >&2
          exit 1
        fi
      fi
      if [[ $GENERATE == 1 ]]; then
        gen=$(jq -r '.generate // empty' <<<"$kind")
        [[ -n "$gen" ]] || { echo "$name can't be generated ($(jq -r .about <<<"$kind")). Set it: nixlab secrets set $name" >&2; exit 1; }
        v=$(openssl rand -hex "$gen")
      elif [[ ! -t 0 ]]; then
        # As for the cluster's values: several lines byte for byte (a key
        # keeps its final newline), one line without it.
        raw=$(cat; printf x); raw=''${raw%x}; one=''${raw%$'\n'}
        if [[ $one == *$'\n'* ]]; then v=$raw; else v=$one; fi
        [[ -n "$v" ]] || { echo "Nothing set: stdin was empty." >&2; exit 1; }
      else
        v=$(ask "$name" "$(jq -r .about <<<"$kind")") || { echo "Nothing set." >&2; exit 1; }
        if jq -e .hash <<<"$kind" >/dev/null; then
          v2=$(ask "$name" "again") || { echo "Nothing set." >&2; exit 1; }
          [[ "$v" == "$v2" ]] || { echo "Not the same: nothing set." >&2; exit 1; }
        fi
      fi
      # A password the nodes keep hashed (one that's a crypt hash already
      # stays as it is).
      if jq -e .hash <<<"$kind" >/dev/null && [[ ! "$v" =~ ^\$[0-9a-z]+\$ ]]; then
        v=$(printf '%s' "$v" | mkpasswd -m sha-512 --stdin)
      fi
      # The cluster SSH key: the private half of vars.nix's clusterSshKey.
      if jq -e .sshKey <<<"$kind" >/dev/null && [[ $FORCE == 0 ]]; then
        want=$(jq -r .clusterSshKey "$NODE_INFO" | cut -d' ' -f1-2)
        pub=$(ssh-keygen -y -f /dev/stdin < <(printf '%s' "$v") 2>/dev/null | cut -d' ' -f1-2 || true)
        if [[ -z "$pub" || "$pub" != "$want" ]]; then
          echo "That isn't the private half of clusterSshKey in vars.nix (you and Colmena log into the nodes with that pair): nothing set. --force sets it anyway." >&2
          exit 1
        fi
      fi
      save_check "$SECRETS"
      node_write "$name" v
      echo "  set $name in $SECRETS"
      save "Node secrets: set $name" "$SECRETS" || exit 1
      node_next "$name"
    }

    node_get() {
      local name=$1 v
      node_has "$name" || { echo "$name isn't set (nixlab secrets set $name)." >&2; exit 1; }
      v=$(sops -d --extract "[\"$name\"]" "$SECRETS" && printf x) || exit 1
      v=''${v%x}
      printf '%s' "$v"
      [[ "$v" == *$'\n' ]] || echo
    }

    FORCE=0 GENERATE=0 QUIET=0 GENERATED_ONLY=0 APPLY=0
    NO_NODES=${if library then "1" else "0"}
    for a in "$@"; do
      case "$a" in
        --yes) YES=1 ;;
        --generated-only) GENERATED_ONLY=1 ;;
        --quiet) QUIET=1 ;;
        --force) FORCE=1 ;;
        --generate) GENERATE=1 ;;
        --no-commit) no_commit=1 ;;
        --apply) APPLY=1 ;;
        # (init and add-wg-user: the cluster's Secrets only.)
        --no-nodes) NO_NODES=1 ;;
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
        list_nodes
        ;;

      sync)
        if [[ $GENERATED_ONLY == 1 ]]; then sync_generated
        else
          # (Before sync: it may add the cluster's values for the nodes there.)
          [[ $NO_NODES == 1 ]] || save_check "$SECRETS"
          sync; sync_nodes
        fi
        ;;

      set)
        name=''${2:?usage: nixlab secrets set <value> [--generate] [--force] [--no-commit] [--apply]}
        load; need_sops_yaml
        if ! jq -e --arg n "$name" '.values | has($n)' <<<"$data" >/dev/null; then
          # Not the cluster's: one of the nodes'?
          if is_node_secret "$name"; then node_set "$name"; exit 0; fi
          if [[ -n "$nodes_err" ]]; then
            echo "No Secret uses a value called $name, and your nodes' config couldn't be read to look for it there ($nodes_err)." >&2
          else
            echo "No Secret and no node uses a value called $name: your config doesn't declare it (see: nixlab secrets list)." >&2
          fi
          exit 1
        fi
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
        if ! jq -e --arg n "$name" '.values | has($n)' <<<"$data" >/dev/null; then
          if is_node_secret "$name"; then node_get "$name"; exit 0; fi
          if [[ -n "$nodes_err" ]]; then
            echo "No Secret uses a value called $name, and your nodes' config couldn't be read to look for it there ($nodes_err)." >&2
          else
            echo "No Secret and no node uses a value called $name: your config doesn't declare it (see: nixlab secrets list)." >&2
          fi
          exit 1
        fi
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
      add-recipient) add_recipient "''${2:-}" ;;
      remove-recipient) remove_recipient "''${2:-}" ;;
      backup-key) backup_key "''${@:2}" ;;

      *)
        echo "usage: nixlab secrets list | sync [--yes | --generated-only] [--no-commit] [--apply] | set <value> [--generate] [--force] [--no-commit] [--apply] | get <value> | edit <ns>/<name> | split-key | add-recipient <age public key> | remove-recipient <age public key> | backup-key [--force-stdout]" >&2
        exit 2
        ;;
    esac
  '';
}
