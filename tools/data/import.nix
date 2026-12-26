# nixlab import data <app> <source>: bring an app's existing data in, from
# outside nixlab, through the catalog's import contract alone
# (lib/catalog/import.nix, docs/catalog-entries-writing.md "The import
# section"): the images an entry recognizes (its own pin, plus popular
# alternatives), where each one's data maps onto the entry's volumes, its
# database (through the entry's handover load path: an import is a handover
# from an outside side) and its optional `after` hook. No app name is ever
# special-cased here: everything app-specific lives in catalog/*.nix.
#
# <source>:
#   <path>                      a local folder
#   user@host:<path>            a folder over SSH
#   docker:<volume>[@host]      a Docker named volume (docker run --rm -v
#                               <volume>:/v alpine tar, on <host> over SSH,
#                               or locally without one)
#   ...tar | ...tar.gz | ...tgz | ...tar.zst | ...zip  (local or over SSH)
#                               an archive, extracted first
#   restic                      a snapshot: --restic-repo <repo>
#                               --restic-snapshot <id> (default: latest)
# --image <name>: which of the entry's recognized images <source> is laid
#   out like (its own ref, or one of import.alternatives); without it, the
#   entry's own pinned image, unconditionally, when it has one; else (an
#   entry with no pinned image of its own, several alternatives), whichever
#   one's paths are the only ones found in <source> (refused, candidates
#   listed, when that's none or more than one).
# --db-dump <file>: a dump of the app's database (for one whose database is
#   a server, not a plain file carried with its volume); see the app's own
#   catalog page for the exact format and file name its load path expects.
# Dry run by default: prints each volume's source path, target, size and
# owner (kept: whatever the target already has), and the database and
# `after` steps. --apply does it: natively, the app is stopped, each volume
# replaced and given back its owner, then started; on Kubernetes, scaled to
# 0, each volume's claim filled through a short-lived helper pod, then
# scaled back up. --force: go ahead past a warned major version downgrade.
{
  pkgs,
  lib,
  mkTool,
  appsData ? null,
  cluster,
  ...
}:

let
  inherit (import ../../lib/images.nix { inherit lib; }) images;
in
mkTool {
  name = "import";
  runtimeInputs = with pkgs; [
    jq
    openssh
    rsync
    gnutar
    gzip
    zstd
    unzip
    coreutils
    gnugrep
    gawk
    nix
  ];
  text = ''
    usage() {
      cat >&2 <<'EOF'
    usage: nixlab import data <app> <source> [--image <name>] [--db-dump <file>]
                               [--restic-repo <repo>] [--restic-snapshot <id>]
                               [--apply] [--force]
    <source>: a folder (local, or user@host:/path over SSH), a Docker named
    volume (docker:<volume>[@host]), an archive (.tar, .tar.gz, .tar.zst,
    .zip; local or over SSH) or "restic" (with --restic-repo and
    --restic-snapshot). Dry run by default; --apply does it.
    EOF
      exit 2
    }
    die() { echo "$*" >&2; exit 1; }
    [[ ''${1:-} == data ]] || usage
    shift
    app="" source="" image="" dbDump="" resticRepo="" resticSnapshot="latest"
    apply=0 force=0
    while [[ $# -gt 0 ]]; do
      case "$1" in
        --image) image=''${2:-}; [[ -n "$image" ]] || usage; shift 2 ;;
        --db-dump) dbDump=''${2:-}; [[ -n "$dbDump" ]] || usage; shift 2 ;;
        --restic-repo) resticRepo=''${2:-}; [[ -n "$resticRepo" ]] || usage; shift 2 ;;
        --restic-snapshot) resticSnapshot=''${2:-}; [[ -n "$resticSnapshot" ]] || usage; shift 2 ;;
        --apply) apply=1; shift ;;
        --force) force=1; shift ;;
        -*) usage ;;
        *)
          if [[ -z "$app" ]]; then app=$1
          elif [[ -z "$source" ]]; then source=$1
          else usage
          fi
          shift ;;
      esac
    done
    [[ -n "$app" && -n "$source" ]] || usage

    ${cluster.shell}
    data=''${NIXLAB_APPS_DATA:-${
      if appsData == null then "" else pkgs.writeText "nixlab-apps.json" (builtins.toJSON appsData)
    }}
    [[ -n "$data" ]] || die "import needs your lab's render (run it from your homelab repo)."
    # The Kubernetes helper pod's own image: nixlab's pinned alpine, by
    # digest (NIXLAB_IMPORT_HELPER_IMAGE: for the tests, a preloaded
    # image's own tag - a cluster with no image of its own by that exact
    # digest would need to pull it, same as any image it's never seen).
    helperImage=''${NIXLAB_IMPORT_HELPER_IMAGE:-${images.alpine}}

    native=$(jq -c --arg a "$app" '.native[$a] // empty' "$data")
    k8s=$(jq -c --arg a "$app" '.kubernetes[$a] // empty' "$data")
    if [[ -z "$native" && -z "$k8s" ]]; then
      echo "No app named \"$app\" in your lab. Its apps with data:" >&2
      jq -r '[(.native | keys[]), (.kubernetes | keys[])] | unique | .[] | "  " + .' "$data" >&2
      exit 2
    fi
    catalogApp=$(jq -c --arg a "$app" '.catalog[$a] // empty' "$data")
    [[ -n "$catalogApp" ]] || die "$app isn't a catalog app (its import contract is per catalog entry): nixlab import data only moves data into a catalog app's own declared volumes."

    # The entry's import contract and nixlab's pinned version for this app
    # (lib/build/versions.nix, the flake's legacyPackages.<system>.nixlabVersions:
    # evaluated here, not baked into every build, the same as nixlab's own
    # update tool does for `plan`). NIXLAB_IMPORT_CONTRACT/NIXLAB_IMPORT_PLAN:
    # files with the same shape, for the tests.
    attr=".#legacyPackages.x86_64-linux.nixlabVersions"
    contractFile=''${NIXLAB_IMPORT_CONTRACT:-}
    if [[ -z "$contractFile" ]]; then
      contractFile=$(mktemp)
      nix eval --json "$attr.importOf" >"$contractFile" 2>/dev/null \
        || die "couldn't read $app's import contract ($attr.importOf): run this from your homelab repository, with network access to evaluate it (docs/importing-data.md)."
    fi
    planFile=''${NIXLAB_IMPORT_PLAN:-}
    if [[ -z "$planFile" ]]; then
      planFile=$(mktemp)
      nix eval --json "$attr.plan" >"$planFile" 2>/dev/null || echo '{}' >"$planFile"
    fi
    contract=$(jq -c --arg a "$app" '.[$a] // empty' "$contractFile")
    [[ -n "$contract" ]] || die "$app's catalog entry has no import contract yet (docs/catalog-entries-writing.md, \"The import section\")."
    images=$(jq -c '.images' <<<"$contract")
    database=$(jq -c '.database' <<<"$contract")
    afterHook=$(jq -c '.after' <<<"$contract")
    versionCommand=$(jq -r '.versionCommand // empty' <<<"$contract")
    pinned=$(jq -r '.pinned // false' <<<"$contract")
    pinnedVersion=$(jq -r --arg a "$app" '.[$a].packageVersion // .[$a].version // empty' "$planFile")

    [[ -z "$dbDump" || "$database" != null ]] \
      || die "$app has no database of its own (its data is files only): drop --db-dump."
    if [[ "$source" == restic ]]; then
      [[ -n "$resticRepo" ]] || die "restic needs --restic-repo <repo> (and --restic-snapshot <id>, default latest)."
    else
      [[ -z "$resticRepo" ]] || die "--restic-repo is only for source \"restic\"."
    fi

    # --- stage the source into a local, read-only directory ($staged) -------
    tmpdirs=()
    cleanup() { local d; for d in "''${tmpdirs[@]:-}"; do [[ -z "$d" ]] || rm -rf "$d"; done; }
    trap cleanup EXIT
    new_tmp() { local d; d=$(mktemp -d); tmpdirs+=("$d"); printf '%s' "$d"; }

    # A source "user@host:/path" (ssh), else local.
    ssh_target="" ssh_path=""
    if [[ "$source" != docker:* && "$source" != restic && "$source" =~ ^[^@/[:space:]]+@[^:/[:space:]]+:.+$ ]]; then
      ssh_target=''${source%%:*}
      ssh_path=''${source#*:}
    fi
    is_archive() { case "$1" in *.tar|*.tar.gz|*.tgz|*.tar.zst|*.zip) return 0 ;; *) return 1 ;; esac; }
    extract_archive() {
      local file=$1 dest=$2
      case "$file" in
        *.zip) unzip -q "$file" -d "$dest" ;;
        *.tar.zst) zstd -dc "$file" | tar -xf - -C "$dest" ;;
        *) tar -xf "$file" -C "$dest" ;;
      esac
    }
    rsync_ssh=(rsync -az -e "$SSH -o BatchMode=yes -o ConnectTimeout=''${sshTimeout:-10}")

    if [[ "$source" == docker:* ]]; then
      rest=''${source#docker:}
      case "$rest" in
        *@*) vol=''${rest%@*}; dhost=''${rest#*@} ;;
        *) vol=$rest; dhost="" ;;
      esac
      staged=$(new_tmp)
      cmd="docker run --rm -v $(printf '%q' "$vol"):/nixlab-import-src:ro -v $staged:/nixlab-import-dst alpine sh -c 'cp -a /nixlab-import-src/. /nixlab-import-dst/'"
      if [[ -n "$dhost" ]]; then on "$dhost" "$cmd" || die "couldn't read the Docker volume \"$vol\" on $dhost (is Docker there, and the volume named that?)."
      else eval "$cmd" || die "couldn't read the Docker volume \"$vol\" (is Docker installed, and the volume named that?)."
      fi
    elif [[ "$source" == restic ]]; then
      command -v restic >/dev/null || die "restic isn't installed: install it to read a restic snapshot (its password: RESTIC_PASSWORD or RESTIC_PASSWORD_FILE, as usual)."
      staged=$(new_tmp)
      restic -r "$resticRepo" restore "$resticSnapshot" --target "$staged" \
        || die "couldn't restore $resticSnapshot from $resticRepo (its password: RESTIC_PASSWORD or RESTIC_PASSWORD_FILE)."
      # restic restores under the snapshot's own absolute path: if there's
      # exactly one top-level entry, descend into it (the common case: a
      # snapshot of one folder), else use the restore root as it is.
      only=$(find "$staged" -mindepth 1 -maxdepth 1)
      if [[ $(wc -l <<<"$only") == 1 && -d "$only" ]]; then staged=$only; fi
    elif [[ -n "$ssh_target" ]]; then
      staged=$(new_tmp)
      if is_archive "$ssh_path"; then
        archiveTmp=$(new_tmp)
        local_archive="$archiveTmp/$(basename "$ssh_path")"
        "''${rsync_ssh[@]}" "$ssh_target:$ssh_path" "$local_archive" \
          || die "couldn't fetch $source over SSH (is it there, and $ssh_target reachable)?"
        extract_archive "$local_archive" "$staged" || die "couldn't extract $local_archive."
      else
        "''${rsync_ssh[@]}" "$ssh_target:''${ssh_path%/}/" "$staged/" \
          || die "couldn't read $source over SSH (is the path there, and $ssh_target reachable)?"
      fi
    else
      [[ -e "$source" ]] || die "\"$source\" doesn't exist. $(usage 2>&1 | head -1)"
      if is_archive "$source"; then
        staged=$(new_tmp)
        extract_archive "$source" "$staged" || die "couldn't extract $source."
      else
        [[ -d "$source" ]] || die "\"$source\" isn't a folder or a recognized archive (.tar, .tar.gz, .tar.zst, .zip)."
        staged=$source
      fi
    fi

    # --- which recognized image $source is laid out like ---------------------
    choose_image() {
      local n matches=() cand ref p allExist
      n=$(jq 'length' <<<"$images")
      if [[ -n "$image" ]]; then
        chosen=$(jq -c --arg r "$image" '[.[] | select(.ref == $r)][0] // empty' <<<"$images")
        [[ -n "$chosen" ]] || die "\"$image\" isn't one of $app's recognized images: $(jq -r '[.[].ref] | join(", ")' <<<"$images")."
        return
      fi
      if [[ "$n" -le 1 ]]; then
        chosen=$(jq -c '.[0] // empty' <<<"$images")
        [[ -n "$chosen" ]] || die "$app's catalog entry recognizes no import images yet (docs/catalog-entries-writing.md, \"The import section\")."
        return
      fi
      # Its own pinned image (always first: lib/catalog/import.nix's
      # recognized = pinned ++ alternatives) is the default, unconditionally
      # ("--image <name>", above): no need to ask the source which it's
      # laid out like (an alternative with no path override, e.g.
      # Vaultwarden's own image on another registry, is the same layout).
      if [[ "$pinned" == true ]]; then
        chosen=$(jq -c '.[0]' <<<"$images")
        return
      fi
      while IFS= read -r cand; do
        ref=$(jq -r '.ref' <<<"$cand")
        allExist=1
        while IFS= read -r p; do
          [[ -n "$p" && "$p" != null ]] || continue
          [[ -e "$staged$p" ]] || { allExist=0; break; }
        done < <(jq -r '.paths[]' <<<"$cand")
        [[ $allExist == 1 ]] && matches+=("$ref")
      done < <(jq -c '.[]' <<<"$images")
      case "''${#matches[@]}" in
        1) chosen=$(jq -c --arg r "''${matches[0]}" '[.[] | select(.ref == $r)][0]' <<<"$images") ;;
        0) die "couldn't tell which image \"$source\" is laid out like: none of $app's recognized images' paths were found there ($(jq -r '[.[].ref] | join(", ")' <<<"$images")). Say --image <name>." ;;
        *) die "\"$source\" is laid out like more than one of $app's recognized images (''${matches[*]}): say --image <name>." ;;
      esac
    }
    chosen=""
    choose_image
    ref=$(jq -r '.ref' <<<"$chosen")

    # --- the per-volume plan: source path, target, size -----------------------
    plan=$(mktemp)
    while IFS=$'\t' read -r vol cpath; do
      [[ -n "$vol" ]] || continue
      vdata=$(jq -c --arg v "$vol" '.volumes[$v] // empty' <<<"$catalogApp")
      if [[ -z "$vdata" ]]; then
        echo "note: $app has no volume named \"$vol\": skipped" >&2
        continue
      fi
      srcPath="$staged$cpath"
      if [[ ! -e "$srcPath" ]]; then
        echo "note: nothing at $cpath in $source for $app's \"$vol\": skipped" >&2
        continue
      fi
      size=$(du -sb "$srcPath" 2>/dev/null | cut -f1)
      printf '%s\t%s\t%s\n' "$vol" "$srcPath" "''${size:-0}" >>"$plan"
    done < <(jq -r '.paths | to_entries[] | "\(.key)\t\(.value)"' <<<"$chosen")
    [[ -s "$plan" ]] || die "nothing of $app's recognized layout ($ref) was found in $source: nothing to import."

    # under <dir> <subPath>: the directory itself, or a subdirectory of it.
    under() { if [[ -z "$2" ]]; then printf '%s' "$1"; else printf '%s/%s' "$1" "$2"; fi; }

    target_of() {
      # vol -> prints "native <path>" or "kubernetes <claim> <path>"
      local vol=$1 vdata kpath
      vdata=$(jq -c --arg v "$vol" '.volumes[$v]' <<<"$catalogApp")
      if [[ -n "$native" ]]; then
        local nativeDir nativeDirs
        nativeDir=$(jq -r '.native' <<<"$vdata")
        nativeDirs=$(jq -r '.nativeDirs[$d] // $d' --arg d "$nativeDir" <<<"$native")
        printf 'native\t%s\n' "$(under "$nativeDirs" "$(jq -r '.subPath.native // ""' <<<"$vdata")")"
      else
        kpath=$(jq -r '.kubernetes' <<<"$vdata")
        kpath=$(under "$kpath" "$(jq -r '.subPath.kubernetes // ""' <<<"$vdata")")
        claim=$(jq -r --arg d "$kpath" '[.volumes[] | select(.path == $d) | .claim][0] // empty' <<<"$k8s")
        [[ -n "$claim" ]] || die "$app has no Kubernetes volume at $kpath for \"$vol\": can't import into it."
        printf 'kubernetes\t%s\t%s\n' "$claim" "$kpath"
      fi
    }

    # --- the database and after steps, as text -------------------------------
    db_desc() {
      if [[ "$database" == null ]]; then echo "No database: its data is files only."
      else
        local engine; engine=$(jq -r '.engine' <<<"$database")
        if [[ "$engine" == sqlite ]]; then
          echo "Database: sqlite, a plain file carried with its volume's data (no separate step)."
        elif [[ -n "$dbDump" ]]; then
          local dumps request dumpFile
          dumps=$(jq -r '.loadPath.dumps' <<<"$database"); request=$(jq -r '.loadPath.request' <<<"$database")
          dumpFile=$(jq -r '.loadPath.dumpFile // empty' <<<"$database")
          echo "Database: postgres, loading $dbDump as $dumps/$dumpFile (then touching $request, restarting $app): see $app's catalog page for the exact dump format it expects."
        else
          echo "Database: postgres, but no --db-dump was given: only files move. Give --db-dump <file> (a dump made the way $app's own catalog page describes) to carry the database over too."
        fi
      fi
    }
    after_desc() {
      [[ "$afterHook" != null ]] || { echo "No step after: nothing to run once its data is in."; return; }
      echo "After: $(jq -r 'if type == "string" then . else (.native // .kubernetes // "(nothing for this runtime)") end' <<<"$afterHook")"
    }
    # Describes the version comparison (never refuses: that's checked
    # separately, only when --apply is given); sets $versionMajorDowngrade.
    versionMajorDowngrade=0
    version_desc() {
      if [[ -z "$versionCommand" ]]; then echo "No version check: this entry has no versionCommand."; return; fi
      local detected
      detected=$(cd "$staged" && eval "$versionCommand" 2>/dev/null) || detected=""
      if [[ -z "$detected" ]]; then echo "Version: couldn't read it ($versionCommand in $staged)."; return; fi
      if [[ -z "$pinnedVersion" ]]; then echo "Source version: $detected (nixlab's own pinned version isn't known here)."; return; fi
      if [[ "$detected" == "$pinnedVersion" ]]; then
        echo "Version: $detected, the same nixlab pins."
        return
      fi
      local lower; lower=$(printf '%s\n%s\n' "$detected" "$pinnedVersion" | sort -V | head -n1)
      if [[ "$lower" == "$pinnedVersion" ]]; then
        echo "Version: $detected, newer than nixlab's $pinnedVersion."
      else
        local dmaj=''${detected%%.*} pmaj=''${pinnedVersion%%.*}
        if [[ "$dmaj" != "$pmaj" ]]; then
          versionMajorDowngrade=1
          echo "Version: $detected, a MAJOR downgrade from nixlab's $pinnedVersion."
        else
          echo "Version: $detected, a downgrade from nixlab's $pinnedVersion."
        fi
      fi
    }

    if [[ $apply == 0 ]]; then
      echo "$app: importing from $source, laid out like $ref (dry run; --apply to do it)."
      while IFS=$'\t' read -r vol srcPath size; do
        IFS=$'\t' read -r tkind ta tb <<<"$(target_of "$vol")"
        if [[ "$tkind" == native ]]; then desc="native, $ta"; else desc="Kubernetes claim $ta at $tb"; fi
        printf '  %-24s %s -> %s (%s bytes, owner kept)\n' "$vol" "$srcPath" "$desc" "$size"
      done <"$plan"
      db_desc
      after_desc
      version_desc
      exit 0
    fi

    version_desc
    if [[ $versionMajorDowngrade == 1 && $force == 0 ]]; then
      die "$app's source is a major version older than nixlab's pinned one (above): it may not start on it. Upgrade the source first, or re-run with --force."
    fi
    echo "Importing $app from $source ($ref) into its own data: it stops while this runs."

    # --- apply: natively -------------------------------------------------------
    if [[ -n "$native" ]]; then
      node=$(jq -r '.node' <<<"$native"); unit=$(jq -r '.unit' <<<"$native")
      host=$(node_address "$node")
      on "$host" "sudo systemctl stop $(printf '%q' "$unit")" || die "couldn't stop $unit on $node."
      while IFS=$'\t' read -r vol srcPath size; do
        IFS=$'\t' read -r _ dir <<<"$(target_of "$vol")"
        owner=$(on "$host" "sudo stat -c %u:%g $(printf '%q' "$dir")" 2>/dev/null) || owner=""
        on "$host" "sudo mkdir -p $(printf '%q' "$dir") && sudo find $(printf '%q' "$dir") -mindepth 1 -delete" \
          || die "couldn't clear $dir on $node."
        "''${rsync_ssh[@]}" --rsync-path="sudo rsync" "$srcPath/" "$user@$host:$dir/" \
          || die "couldn't copy $vol into $dir on $node."
        [[ -z "$owner" ]] || on "$host" "sudo chown -R $(printf '%q' "$owner") $(printf '%q' "$dir")" || true
        echo "  $vol -> $dir"
      done <"$plan"
      dbApplied=0
      if [[ "$database" != null ]] && [[ "$(jq -r '.engine' <<<"$database")" == postgres ]] && [[ -n "$dbDump" ]]; then
        dumps=$(jq -r '.loadPath.dumps' <<<"$database"); request=$(jq -r '.loadPath.request' <<<"$database")
        dumpFile=$(jq -r '.loadPath.dumpFile // empty' <<<"$database")
        [[ -n "$dumpFile" ]] || die "$app's catalog entry has no meta.dbRestore.dumpFile (the exact name its load path expects): docs/catalog-entries-writing.md."
        "''${rsync_ssh[@]}" --rsync-path="sudo rsync" "$dbDump" "$user@$host:$dumps/$dumpFile" \
          || die "couldn't copy $dbDump to $dumps/$dumpFile on $node."
        on "$host" "sudo touch $(printf '%q' "$request")" || die "couldn't ask for the database to load ($request)."
        stopUnits=$(jq -r '.loadPath.native.stop // [] | join(" ")' <<<"$database")
        startUnits=$(jq -r '.loadPath.native.start // [] | join(" ")' <<<"$database")
        [[ -z "$stopUnits" ]] || on "$host" "sudo systemctl stop $stopUnits" || true
        on "$host" "sudo systemctl start ''${startUnits:-$(printf '%q' "$unit")}" \
          || die "couldn't start $app's database units on $node."
        dbApplied=1
      fi
      [[ $dbApplied == 1 ]] || on "$host" "sudo systemctl start $(printf '%q' "$unit")" || die "couldn't start $unit on $node."
      if [[ "$afterHook" != null ]]; then
        afterCmd=$(jq -r 'if type == "string" then . else (.native // empty) end' <<<"$afterHook")
        [[ -z "$afterCmd" ]] || on "$host" "$afterCmd" \
          || echo "note: $app's after step failed on $node ($afterCmd): run it yourself once it's settled." >&2
      fi
      echo "$app is back up on $node."
    else
      # --- apply: on Kubernetes ------------------------------------------------
      ns=$(jq -r '.namespace' <<<"$k8s")
      w=$(jq -c --arg a "$app" '(.workloads // {})[$a] // empty' "$data")
      [[ -n "$w" ]] || die "$app isn't running anywhere nixlab knows on Kubernetes."
      kind=$(jq -r '.kind' <<<"$w"); wname=$(jq -r '.name' <<<"$w")
      master=$(first_master) || die "No master answered over SSH (''${masters[*]}): can't reach the cluster."
      k="sudo kubectl --kubeconfig ${cluster.kubeconfig} -n $(printf '%q' "$ns")"
      helper="nixlab-import-$(date +%s)"
      claims=()
      while IFS=$'\t' read -r vol srcPath size; do
        tgt=$(target_of "$vol")
        [[ "$tgt" == kubernetes* ]] || continue
        claim=$(cut -f2 <<<"$tgt")
        claims+=("$claim")
      done <"$plan"
      [[ ''${#claims[@]} -gt 0 ]] || die "nothing of $app's layout maps onto a Kubernetes volume: nothing to import."
      replicas=$(on "$master" "$k get $(printf '%q' "$kind/$wname") -o jsonpath='{.spec.replicas}'") || replicas=1
      on "$master" "$k scale $(printf '%q' "$kind/$wname") --replicas=0" || die "couldn't scale $app to 0."
      on "$master" "$k wait --for=delete pod -l app.kubernetes.io/name=$(printf '%q' "$wname") --timeout=120s" || true
      mounts="" vols=""
      i=0
      for claim in "''${claims[@]}"; do
        mounts="$mounts{\"name\":\"v$i\",\"mountPath\":\"/nixlab-import/$claim\"},"
        vols="$vols{\"name\":\"v$i\",\"persistentVolumeClaim\":{\"claimName\":\"$claim\"}},"
        i=$((i + 1))
      done
      overrides="{\"spec\":{\"restartPolicy\":\"Never\",\"containers\":[{\"name\":\"importer\",\"image\":\"$helperImage\",\"command\":[\"sleep\",\"3600\"],\"volumeMounts\":[''${mounts%,}]}],\"volumes\":[''${vols%,}]}}"
      cleanup_pod() { on "$master" "$k delete pod $(printf '%q' "$helper") --ignore-not-found --wait=false" 2>/dev/null || true; }
      trap 'cleanup_pod; cleanup' EXIT
      on "$master" "$k run $(printf '%q' "$helper") --image=$(printf '%q' "$helperImage") --restart=Never --overrides=$(printf '%q' "$overrides")" \
        || die "couldn't start the helper pod to copy $app's data in."
      on "$master" "$k wait --for=condition=Ready pod/$(printf '%q' "$helper") --timeout=120s" \
        || die "the helper pod never became ready: $k describe pod/$helper on $master."
      remoteStage="/tmp/nixlab-import-$(date +%s)"
      on "$master" "mkdir -p $(printf '%q' "$remoteStage")"
      while IFS=$'\t' read -r vol srcPath size; do
        tgt=$(target_of "$vol")
        [[ "$tgt" == kubernetes* ]] || continue
        claim=$(cut -f2 <<<"$tgt")
        "''${rsync_ssh[@]}" "$srcPath/" "$user@$master:$remoteStage/$claim/" || die "couldn't stage $vol for $app."
        owner=$(on "$master" "$k exec $(printf '%q' "$helper") -- stat -c %u:%g $(printf '%q' "/nixlab-import/$claim")" 2>/dev/null) || owner=""
        on "$master" "$k exec $(printf '%q' "$helper") -- find $(printf '%q' "/nixlab-import/$claim") -mindepth 1 -delete" \
          || die "couldn't clear the claim $claim."
        on "$master" "$k cp $(printf '%q' "$remoteStage/$claim/.") $(printf '%q' "$ns/$helper:/nixlab-import/$claim/")" \
          || die "couldn't copy $vol into the claim $claim."
        [[ -z "$owner" ]] || on "$master" "$k exec $(printf '%q' "$helper") -- chown -R $(printf '%q' "$owner") $(printf '%q' "/nixlab-import/$claim")" || true
        echo "  $vol -> $ns/$claim"
      done <"$plan"
      if [[ "$database" != null ]] && [[ "$(jq -r '.engine' <<<"$database")" == postgres ]] && [[ -n "$dbDump" ]]; then
        dumps=$(jq -r '.loadPath.dumps' <<<"$database"); request=$(jq -r '.loadPath.request' <<<"$database")
        dumpFile=$(jq -r '.loadPath.dumpFile // empty' <<<"$database")
        [[ -n "$dumpFile" ]] || die "$app's catalog entry has no meta.dbRestore.dumpFile (the exact name its load path expects): docs/catalog-entries-writing.md."
        dumpsClaim=$(jq -r --arg d "$dumps" '[.volumes[] | select(.path == $d) | .claim][0] // empty' <<<"$k8s")
        if [[ -n "$dumpsClaim" ]]; then
          requestInClaim="/nixlab-import/$dumpsClaim''${request#"$dumps"}"
          "''${rsync_ssh[@]}" "$dbDump" "$user@$master:$remoteStage/dump" || die "couldn't stage the database dump."
          if on "$master" "$k cp $(printf '%q' "$remoteStage/dump") $(printf '%q' "$ns/$helper:/nixlab-import/$dumpsClaim/$dumpFile")" \
            && on "$master" "$k exec $(printf '%q' "$helper") -- touch $(printf '%q' "$requestInClaim")"; then
            :
          else
            echo "note: couldn't ask for $app's database to load from $dumpFile (touch $request yourself after it comes up)." >&2
          fi
        fi
      fi
      cleanup_pod
      on "$master" "rm -rf $(printf '%q' "$remoteStage")" || true
      on "$master" "$k scale $(printf '%q' "$kind/$wname") --replicas=''${replicas:-1}" || die "couldn't scale $app back up."
      on "$master" "$k rollout status $(printf '%q' "$kind/$wname") --timeout=15m" || die "$app didn't come back up: $k describe $kind/$wname on $master."
      if [[ "$afterHook" != null ]]; then
        afterCmd=$(jq -r 'if type == "string" then . else (.kubernetes // empty) end' <<<"$afterHook")
        [[ -z "$afterCmd" ]] || on "$master" "$k exec $(printf '%q' "$kind/$wname") -- sh -c $(printf '%q' "$afterCmd")" \
          || echo "note: $app's after step failed in $ns ($afterCmd): run it yourself once it's settled." >&2
      fi
      echo "$app is back up in $ns."
    fi
  '';
}
