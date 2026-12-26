# nix run .#new -- <kind> <name>: start something new from a skeleton.
#
# In nixlab's repository (library):
#   catalog-app <name>        catalog/<name>.nix (docs/catalog-entries.md), its
#                             docs stub (catalog/docs/<name>.nix), its
#                             image's stub in pins/default.nix, its changie
#                             fragment (.changes/unreleased/) and its place
#                             in a catalog VM test; it gets its own page
#                             automatically (docs/apps/<name>.md,
#                             catalog/_apps-page.nix)
#   platform-service <name> [--area core]
#                             modules/k8s/platform/<area>/<name>.nix, picked
#                             up automatically (modules/k8s/nixidy.nix
#                             imports every platform/<area>/ module: no
#                             import to add), behind its switch
#                             (<name>.enable: modules/vars/options.nix, its
#                             page in modules/vars/doc.nix, and
#                             vars.features.<name>: modules/vars/derived/features.nix), its
#                             image's stub, its changie fragment
# In a homelab repo:
#   app <name> <image> <port> [--no-commit]
#                             apps/<name>.nix: nixlab new-app's, as it is
#
# A skeleton has every field it needs, each decision of the author's
# marked with a `# TODO(new): <field>:` line, and the image pinned as
# "TODO-registry/<name>:TAG@sha256:TODO": the build refuses it, naming what's
# left, until it's filled in (lib/todo.nix, lib/pins.nix). The pin is
# written by the update tool, in pins/default.nix's one layout. The
# templates are here, in Nix; the script fills in the names and finds where
# the other files take a line.
{
  pkgs,
  lib,
  mkTool,
  library,
  # nixlab-update (its _pins-json and _write-pins: the pins' one writer),
  # nixlab-new-app (a homelab repo's apps).
  updateTool,
  newAppTool ? null,
  ...
}:

let
  # Names nixlab itself uses (namespaces, hosts), beyond the catalog's,
  # the platform's and the pins'.
  reserved = [
    "apps"
    "argocd"
    "default"
  ];

  # @NAME@ is filled in by the script.
  catalogTemplate = ''
    # @NAME@ in nixlab's catalog: docs/catalog-entries.md says what each part
    # is. `nix run .#new` wrote it: each "# TODO(new): <field>:" line is a
    # decision of yours, and the build refuses this entry, naming them, until
    # every one is gone (decide, then delete the line). Then put its image in
    # pins/default.nix (images.@NAME@, by tag and digest) and run
    # `nix run .#fix` (pins/lock.json, docs/catalog.md).
    { lib, ... }:

    let
      inherit (import ../../lib/images.nix { inherit lib; }) images;
      # TODO(new): port: the port it listens on, on both sides
      port = 8080;
      # Its data: each volume's size, its path natively and where its image
      # keeps the same files (more in catalog/handover/@NAME@.nix, only if
      # it needs something special: docs/catalog-entries.md).
      # TODO(new): volumes: what it keeps across reboots, how big it may grow, and where its image keeps what its NixOS module keeps in /var/lib/@NAME@
      volumes.data = {
        size = "1Gi";
        native = "/var/lib/@NAME@";
        kubernetes = "/data";
      };
    in
    {
      meta = {
        # TODO(new): meta.category: its group on the catalog page (Media, Files, Development, Privacy, Monitoring, Security, ...)
        category = "TODO";
        # TODO(new): meta.description: one sentence on what it does for you
        description = "TODO";
        # TODO(new): meta.homepage: its project's page
        homepage = "TODO";
        # TODO(new): meta.health: a path that answers (2xx or 3xx) once it's up: the status page and the tests ask it
        health = "/";
        # TODO(new): meta.exposure: who reaches it by default ("lan"; "vpn" for an app that holds secrets)
        exposure = "lan";
        # "standard" (one recommended form): the safer default until this
        # entry has both sides, their parity and switching proven
        # (docs/catalog-entries.md, "Catalog tiers"); promote it to
        # "popular" there once it does, and there's demand for it.
        tier = "standard";
        # With single sign-on (docs/sso.md), its OIDC callback paths:
        # sso.redirectPaths = [ "/oauth2/callback" ];
        # It already gets its own page, docs/apps/@NAME@.md, generated
        # automatically; an extra page of its own in docs/, linked from it:
        # guide = "@NAME@.md";
        # Its display name on the website's Apps page (default: its name)
        # and its icon there, named in pins/default.nix icons.names (an
        # icon of homarr-labs/dashboard-icons, svg/<icon>.svg): add it
        # there, then `nix run .#fix` (pins/lock.json).
        # title = "Display Name";
        # icon = "icon-name";
      };

      # Its own secrets, generated like the platform's (docs/catalog-entries.md,
      # Secrets): its NixOS module reads app.secretFiles.<secret>.<key>.
      # secrets.admin.password.generate = 24;

      # Which side's version is the source of truth, so both run the same
      # release (a database a newer one migrated may not open in an older
      # one), kept so by `nix run .#fix` (docs/catalog-entries.md, Versions):
      #   "nixpkgs": nixpkgs' package (version.package, default its name) is;
      #     fix pins the image's tag to its version, Renovate never bumps it.
      #     Pick it when nixpkgs' package is current enough.
      #   "image": the image's tag is (Renovate bumps it); its native package
      #     is overridden to that version, fix computing its hashes. Pick it
      #     when nixpkgs lags behind: it also needs version.sources and
      #     version.override (catalog/uptime-kuma.nix is one).
      # Its image's tag is version.tagPrefix + the version + version.tagSuffix.
      # TODO(new): version.follows: which side is the source of truth ("nixpkgs" or "image")
      version.follows = "nixpkgs";

      # Its NixOS module: natively, and on Kubernetes as a NixOS image when
      # allowed.
      native = {
        inherit port;
        # TODO(new): native.nixos: its NixOS module's settings: the same defaults as the image's below (sign-ups off, listening beyond localhost, the port)
        nixos = app: {
          services.@NAME@ = {
            enable = true;
          };
        };
      };

      # Its official image on Kubernetes: nixlab.webApp's arguments (env,
      # runAsUser, ...). Or its upstream Helm chart instead:
      # app: { chart = "<repo>/<chart>"; values = { }; } (a pin in
      # pins/default.nix: docs/catalog-entries.md).
      # TODO(new): kubernetes: the image's settings, with the same defaults as natively
      kubernetes = app: {
        image = images.@NAME@;
        env = { };
      };
      inherit volumes;

      # The defaults both sides must agree on, the security-relevant ones
      # above all: the catalog-parity check compares them.
      # TODO(new): parity: the same settings, read from each side
      parity = {
        native = config: { };
        kubernetes = k: { };
      };

      # Its import section (docs/catalog-entries-writing.md, "The import
      # section"): mostly derived already (its pinned image above, its
      # volumes); add only what isn't, researched per app:
      # import.alternatives = [ "lscr.io/linuxserver/@NAME@" ]; # popular, maintained images besides its own pin
      # import.paths."lscr.io/linuxserver/@NAME@".data = "/config"; # only where an alternative's own layout differs
      # import.database = "sqlite"; # or "postgres" (then also give meta.dbRestore, its load path)
      # import.after = "..."; # a step once imported data is in place, same shape as a handover hook
    }
  '';

  # Its docs, a sibling of the entry (never the entry itself: it's hashed
  # into its NixOS image's tag). @NAME@ is filled in by the script.
  docsTemplate = ''
    # @NAME@'s docs, merged into catalog/@NAME@.nix's meta.docs by the
    # catalog loader (lib/catalog.nix): never in the entry itself.
    # docs/catalog-entries.md, "Docs for your entry".
    {
      # TODO(new): firstSteps: what to do once it's enabled, one string per step
      firstSteps = [
        "TODO"
      ];
    }
  '';

  # @NAME@, @CAMEL@ (its switch's name) and @AREA@ are filled in by the
  # script.
  platformTemplate = ''
    # @NAME@: one of the platform's services, on Kubernetes. `nix run .#new`
    # wrote it, its switch (@CAMEL@.enable: modules/vars/options.nix, read
    # here as vars.features.@CAMEL@: modules/vars/derived/features.nix) and its
    # image's pin (pins/default.nix images.@NAME@). Each
    # "# TODO(new): <field>:" line is a decision of yours: the render refuses
    # this file, naming them, until every one is gone (decide, then delete the
    # line). Then `nix run .#fix`. docs/developing.md: Adding a platform
    # service.
    {
      lib,
      vars,
      nixlab,
      ...
    }:

    let
      name = "@NAME@";
    in
    {
      # TODO(new): description: what it does for the lab, in the comment above and in its switch's description (modules/vars/options.nix, derived.nix)
      config = lib.mkIf vars.features.@CAMEL@ (
        # Its image, through nixlab.webApp (docs/adding-charts.md has every
        # argument). For an upstream Helm chart instead: pin it in
        # pins/default.nix (charts."<repo>/<chart>") and declare
        # applications.''${name}.helm.releases.''${name} with
        # chart = charts.<repo>.<chart> (core/longhorn.nix is one).
        nixlab.webApp {
          inherit name;
          image = nixlab.images.@NAME@;
          # TODO(new): port: the port it serves on
          port = 8080;
          # Its web UI, at https://@NAME@.<domain>: "lan" (your LAN and the
          # VPN), "vpn", "public" or "none". host = null: no route at all.
          # TODO(new): exposure: who reaches its UI (or host = null, without one)
          exposure = "lan";
          # TODO(new): resources: what it requests, and its memory limit
          resources = {
            requests = {
              cpu = "10m";
              memory = "32Mi";
            };
            limits.memory = "128Mi";
          };
        }
      );
    }
  '';

  # Its switch, in modules/vars/options.nix (a section takes only the
  # settings it lists).
  optionTemplate = ''
    # TODO(new): @CAMEL@: what it is, in its section's description, and whether it's on by default
    @CAMEL@ = section "@NAME@, on Kubernetes (modules/k8s/platform/@AREA@/@NAME@.nix)." {
      enable = enable "Run @NAME@." false;
    };
  '';

  templates = {
    catalog = pkgs.writeText "catalog-app.nix" catalogTemplate;
    docs = pkgs.writeText "catalog-app-docs.nix" docsTemplate;
    platform = pkgs.writeText "platform-service.nix" platformTemplate;
    option = pkgs.writeText "platform-option.nix" optionTemplate;
  };

  usage =
    if library then
      ''
        Usage: nix run .#new -- catalog-app <name>
               nix run .#new -- platform-service <name> [--area core]
        <name>: kebab-case (lowercase letters, digits, dashes), not one nixlab has.''
    else
      ''
        Usage: nixlab new app <name> <image> <port> [--no-commit]
        (the same as nixlab new-app; catalog apps and platform services are
        made in nixlab's own repository).'';
in
(mkTool {
  name = "new";
  runtimeInputs =
    (with pkgs; [
      coreutils
      gawk
      gnugrep
      gnused
      git
      jq
      nixfmt
    ])
    ++ [ updateTool ]
    ++ lib.optional (newAppTool != null) newAppTool;
  text =
    if !library then
      ''
        case "''${1:-}" in
          app) shift; exec nixlab-new-app "$@" ;;
          catalog-app|platform-service)
            echo "nixlab new $1: in nixlab's own repository (your own app: nixlab new app <name> <image> <port>)." >&2; exit 2 ;;
          *) cat >&2 <<'EOF'
        ${usage}
        EOF
            exit 2 ;;
        esac
      ''
    else
      ''
        die() { echo "$*" >&2; exit 1; }
        usage() { cat >&2 <<'EOF'
        ${usage}
        EOF
        exit 2; }

        kind=''${1:-} name=''${2:-} area=core
        [[ -n $kind && -n $name ]] || usage
        shift 2
        while [[ $# -gt 0 ]]; do
          case "$1" in
            --area) area=''${2:-}; shift 2 || usage ;;
            *) usage ;;
          esac
        done
        case "$kind" in catalog-app|platform-service) ;; *) usage ;; esac

        # A name: kebab-case (it becomes a namespace, a host and file names),
        # and nobody's yet.
        [[ $name =~ ^[a-z][a-z0-9]*(-[a-z0-9]+)*$ && ''${#name} -le 40 ]] \
          || die "\"$name\": a name is kebab-case: lowercase letters and digits, words joined by dashes (e.g. uptime-kuma), at most 40 characters."
        case "$name" in
          ${lib.concatStringsSep "|" reserved}) die "\"$name\" is nixlab's own name, pick another." ;;
        esac
        # Its switch's name: fooBar for foo-bar.
        camel=$(sed -E 's/-([a-z0-9])/\U\1/g' <<<"$name")
        options=modules/vars/options.nix derived=modules/vars/derived/features.nix
        doc=modules/vars/doc.nix
        pins=$(nixlab-update _pins-json) || die "couldn't read pins/default.nix"
        [[ ! -e catalog/$name.nix && ! -e catalog/$name ]] || die "\"$name\" is a catalog app already (catalog/$name)."
        for f in modules/k8s/platform/*/"$name".nix modules/k8s/platform/*/"$name"; do
          [[ ! -e $f ]] || die "\"$name\" is a platform service already ($f)."
        done
        ! grep -qE "^    $camel =" "$options" || die "\"$camel\" is a setting already ($options)."
        jq -e --arg n "$name" '.images // {} | has($n) | not' <<<"$pins" >/dev/null \
          || die "\"$name\" is pinned already (pins/default.nix images.$name)."

        # fill <template> <file>: the template with the names filled in.
        fill() {
          sed -e "s|@NAME@|$name|g" -e "s|@CAMEL@|$camel|g" -e "s|@AREA@|$area|g" "$1"
        }
        # insert_after <file> <awk pattern> <text>: the text after the last
        # line matching (one place, found or refused).
        # (awk reads the pattern and the text from its environment: as they
        # are, no escapes.)
        insert_after() {
          local file=$1 out
          out=$(pat=$2 text=$3 awk '
            NR == FNR { if ($0 ~ ENVIRON["pat"]) last = FNR; next }
            { print } FNR == last { print ENVIRON["text"] }
            END { if (!last) exit 1 }' "$file" "$file") \
            || die "couldn't find where to add $name in $file (after a line like /$2/): add it by hand."
          printf '%s\n' "$out" >"$file"
        }
        # insert_before_close <file> <awk pattern> <text>: the text at the
        # end of the block that opens at the first line matching (before the
        # next line at its indentation that closes it).
        insert_before_close() {
          local file=$1 out
          out=$(pat=$2 text=$3 awk '
            !open && !done && $0 ~ ENVIRON["pat"] { open = 1; match($0, /^ */); closer = substr($0, 1, RLENGTH) "};" }
            open && $0 == closer { print ENVIRON["text"]; open = 0; done = 1 }
            { print }
            END { if (!done) exit 1 }' "$file") \
            || die "couldn't find where to add $name in $file (in the block of /$2/): add it by hand."
          printf '%s\n' "$out" >"$file"
        }
        # A changie fragment (.changes/unreleased/<name>.yaml), kind New:
        # CONTRIBUTING.md, Submitting changes.
        changelog() {
          changelogFile=".changes/unreleased/$name.yaml"
          mkdir -p .changes/unreleased
          printf 'kind: New\nbody: |-\n  %s\n' "$1" >"$changelogFile"
        }
        # The image's stub, through the update tool: pins/default.nix in its
        # one layout.
        pin_stub() {
          jq --arg n "$name" --arg r "TODO-registry/$name:TAG@sha256:TODO" '.images[$n] = $r' <<<"$pins" \
            | nixlab-update _write-pins || die "couldn't write pins/default.nix"
        }
        written=()

        if [[ $kind == catalog-app ]]; then
          file=catalog/$name.nix
          fill ${templates.catalog} >"$file"
          written+=("$file")
          mkdir -p catalog/docs
          docsFile=catalog/docs/$name.nix
          fill ${templates.docs} >"$docsFile"
          written+=("$docsFile")
          git add --intent-to-add "$docsFile" 2>/dev/null || true
          pin_stub
          changelog "**$name in the catalog** (\`apps.$name.enable = true\`): TODO(new): one line on what it does for you."
          # Tested with the catalog's other apps (tests/vm/catalog.nix): it
          # comes up, answers through the gateway, and again after a restart.
          vm_out=$(app="    \"$name\"" awk '
            /^  vm-catalog-1 = / { group = 1 }
            group && /^    apps = \[/ { list = 1 }
            list && /^    \];/ { print ENVIRON["app"]; list = 0; group = 0; done = 1 }
            { print }
            END { if (!done) exit 1 }' tests/vm/default.nix) \
            || die "couldn't add $name to vm-catalog-1 in tests/vm/default.nix: add it to a vm-catalog-* group by hand."
          printf '%s\n' "$vm_out" >tests/vm/default.nix
          written+=(tests/vm/default.nix)
          next="fill in each \"# TODO(new):\" line of $file and $docsFile (the build names those left), its image in pins/default.nix (images.$name), and its changie fragment ($changelogFile)"
        else
          areas=()
          for d in modules/k8s/platform/*/; do
            d=''${d%/}; [[ -e $d/default.nix ]] || areas+=("''${d##*/}")
          done
          [[ " ''${areas[*]} " == *" $area "* ]] || die "--area: one of ''${areas[*]} (modules/k8s/platform/<area>/)."
          file=modules/k8s/platform/$area/$name.nix
          fill ${templates.platform} >"$file"
          written+=("$file" "$options" "$doc" "$derived")
          insert_before_close "$options" '^  options = \{$' "$(fill ${templates.option})"
          insert_after "$doc" '^        "certManager"$' "        \"$camel\""
          insert_before_close "$derived" '^    features = \{$' "      $camel = bool \"$name (modules/k8s/platform/$area/$name.nix).\";"
          insert_before_close "$derived" '^    features = lib\.mapAttrs \(_: on: on && d\.kube\) \{$' "      $camel = config.$camel.enable;"
          pin_stub
          changelog "**$name, a platform service** (\`$camel.enable = true\`): TODO(new): one line on what it does for the lab."
          next="fill in each \"# TODO(new):\" line of $file and $options (the render names those left), its image in pins/default.nix (images.$name), and its changie fragment ($changelogFile)"
        fi
        nixfmt "''${written[@]}" || die "nixfmt refused what was written (above): fix it by hand."
        written+=(pins/default.nix "$changelogFile")
        # Flakes only see the files git knows about.
        git add --intent-to-add "$file" "$changelogFile" 2>/dev/null || true
        echo "Wrote ''${written[*]}."
        echo "Next: $next; then nix run .#fix."
      '';
})
// {
  # For the tests (tests/unit/scaffold.nix).
  inherit
    catalogTemplate
    docsTemplate
    platformTemplate
    optionTemplate
    ;
}
