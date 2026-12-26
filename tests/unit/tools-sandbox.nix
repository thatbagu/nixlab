# The `nix run` helpers, run for real in the build sandbox against a copy of
# the repo (throwaway $HOME, no network): init must produce working, complete,
# encrypted secrets and be idempotent; add-wg-user must store keys and print
# the right config; new-app must scaffold and refuse bad names.
{
  mkNixlab,
  mkTools,
  pkgs,
  templateVars,
  testLib,
  tools,
}:

let
  inherit (pkgs) lib;
  # The template's Secrets plus a database's (nixlab.database), whose
  # password applies itself, and one of your own whose password
  # `nixlab secrets set` guards (`database`).
  databaseTools = mkTools {
    vars = templateVars;
    secretsData = {
      inherit
        ((mkNixlab {
          vars = templateVars;
          secretsFile = ../../template/secrets.yaml.example;
          hardwareConfig = _: ../../template/hosts/example/hardware-configuration.nix;
          extraAppModules = [
            (
              { nixlab, ... }:
              nixlab.database {
                name = "myapp-db";
                namespace = "myapp";
              }
            )
            # A database of your own whose password doesn't follow its
            # Secret: `database` says how to change it there.
            {
              nixlab.appSecrets.legacy-db = {
                namespace = "myapp";
                keys.password = {
                  generate = 32;
                  database = "kubectl -n myapp exec legacy-db -- psql -c \"ALTER USER app PASSWORD '<new password>'\"";
                };
              };
            }
          ];
        }).nixidyEnv.config.nixlab.secrets
        )
        declared
        values
        ;
    };
  };
  decrypt = "SOPS_AGE_KEY_FILE=$HOME/.config/sops/age/keys.txt sops -d secrets.yaml";
  # A fresh copy of the template, in git, in ../<dir>.
  fresh =
    dir:
    "cp -r ${../../template} ../${dir} && chmod -R u+w ../${dir} && cd ../${dir} && git init -q && git add -A";
  init = env: "printf 'pw-test-1\\npw-test-1\\n' | ${env} nixlab-init";
  # One update per app (lib/pin-owners.nix, lib/update-units.nix): a
  # platform service's chart and its image, an image nobody owns, and the
  # parts of an update run (as list finds them) to group.
  digest = n: "sha256:${lib.fixedWidthString 64 n ""}";
  groupPins = pkgs.writeText "default.nix" ''
    {
      charts."longhorn/longhorn" = { repo = "https://charts.longhorn.io/"; version = "1.13.0"; };
      images = {
        longhornio-longhorn-ui = { from = "chart:longhorn/longhorn"; ref = "docker.io/longhornio/longhorn-ui:v1.13.0@${digest "1"}"; };
        mine = "docker.io/me/mine:1@${digest "2"}";
        test-alpine = { from = "test"; ref = "docker.io/library/alpine:3.22"; };
      };
    }
  '';
  groupParts = pkgs.writeText "parts.tsv" (
    lib.concatMapStrings (p: lib.concatStringsSep "\t" p + "\n") [
      [
        "chart"
        "charts"
        "longhorn/longhorn"
        "chart:longhorn/longhorn"
        "chart longhorn/longhorn 1.13.0 → 1.13.1"
      ]
      [
        "chart-image"
        "images"
        "longhornio-longhorn-ui"
        "chart-image:longhornio-longhorn-ui"
        "chart image longhorn-ui (new digest)"
      ]
      [
        "chart-major"
        "charts"
        "longhorn/longhorn"
        "chart-major:longhorn/longhorn"
        "chart longhorn/longhorn 1.13.0 → 2.0.0 (major)"
      ]
      [
        "image"
        "images"
        "mine"
        "image:docker.io/me/mine:1"
        "image docker.io/me/mine:1 (new digest)"
      ]
      [
        "image-tag"
        "images"
        "mine"
        "image-tag:docker.io/me/mine:1"
        "image docker.io/me/mine 1 → 1.1"
      ]
      [
        "input"
        "-"
        "nixpkgs"
        "input:nixpkgs"
        "nixpkgs"
      ]
    ]
  );
  unitIs =
    id: jq:
    "jq -e --arg id '${id}' '[.[] | select(.id == $id)] | length == 1 and (.[0] | ${jq})' ../units.json >/dev/null";
  renovateWithMarkers = pkgs.writeText "renovate.json5" ''
    {
      extends: ["github>nixlab-sh/nixlab//renovate/default.json5"],
      packageRules: [
        { matchPackageNames: ["mine"], enabled: false },
        // BEGIN nixlab update groups: written by `nix run .#fix` (one update per app); don't edit
        // END nixlab update groups
      ],
    }
  '';
  renovateBare = pkgs.writeText "renovate.json5" ''
    {
      extends: ["github>nixlab-sh/nixlab//renovate/default.json5"],
    }
  '';
  dbSecrets = lib.getExe databaseTools.secrets;
in
{
  tools = testLib.mkSandboxTest {
    name = "tools";
    runtimeInputs =
      (lib.attrValues tools)
      ++ (with pkgs; [
        sops
        git
        yq-go
        jq
        wireguard-tools
        nix
      ]);
    setup = ''
      # A homelab repo, as `nix flake init -t nixlab` creates it.
      cp -r ${../../template} repo && chmod -R u+w repo && cd repo
    '';
    steps = [
      # Only the node password is asked; the cluster's Secrets are generated,
      # and values from elsewhere (the Cloudflare token) aren't asked without a
      # terminal: they're left for `secrets set`.
      {
        desc = "init runs";
        succeed = "printf 'pw-test-1\\npw-test-1\\n' | nixlab-init >/dev/null";
      }
      {
        desc = "init created the age and SSH keys";
        succeed = "test -f $HOME/.config/sops/age/keys.txt && test -f $HOME/.ssh/nixlab-cluster";
      }
      {
        desc = "without a terminal or NIXLAB_SHAPE, init leaves the lab's shape alone";
        succeed = "grep -q '^  profile = \"cluster\";' vars.nix && ! grep -q 'kubernetes.enable' vars.nix";
      }
      {
        desc = "NIXLAB_SHAPE=simple: one machine, no Kubernetes, and vars.nix still evaluates";
        succeed = lib.concatStringsSep " && " [
          (fresh "simple")
          "${init "NIXLAB_SHAPE=simple"} >/dev/null"
          "grep -q '^  profile = \"single\";' vars.nix && grep -q '^  kubernetes.enable = false;' vars.nix"
          "[ \"$(nix-instantiate --eval -E '(import ./vars.nix).kubernetes.enable' 2>/dev/null)\" = false ]"
        ];
      }
      # A changed shape changes the cluster's Secrets: init syncs them with the
      # repo's secrets tool evaluated anew; here (offline, the flake can't
      # evaluate) it says so and syncs with what it knows.
      {
        desc = "a changed shape: init re-evaluates the repo for the sync (offline: says it couldn't)";
        succeed = lib.concatStringsSep " && " [
          "cp -r ${../../template} ../simple2 && chmod -R u+w ../simple2 && cd ../simple2"
          "printf 'pw-test-1\\npw-test-1\\n' | NIXLAB_SHAPE=simple nixlab-init > out 2>&1"
          "grep -q \"couldn't evaluate your repo with the new settings\" out"
        ];
      }
      {
        desc = "NIXLAB_SHAPE=single: one machine, with Kubernetes";
        succeed = lib.concatStringsSep " && " [
          (fresh "single")
          "${init "NIXLAB_SHAPE=single"} >/dev/null"
          "grep -q '^  profile = \"single\";' vars.nix && ! grep -q 'kubernetes.enable' vars.nix"
        ];
      }
      {
        desc = "a bad NIXLAB_SHAPE is refused";
        fail = "cp -r ${../../template} ../bad && chmod -R u+w ../bad && cd ../bad && NIXLAB_SHAPE=nope nixlab-init </dev/null >/dev/null 2>&1";
      }
      {
        desc = "init wrote the age key into .sops.yaml";
        fail = "grep -q age1REPLACE .sops.yaml";
      }
      {
        desc = "init wrote clusterSshKey into vars.nix";
        fail = "grep -q REPLACE_WITH_YOUR_PUBLIC_KEY vars.nix";
      }
      {
        desc = "secrets.yaml is encrypted";
        succeed = "grep -q 'ENC\\[' secrets.yaml";
      }
      {
        desc = "init gave the cluster its own age key: it opens secrets/k8s/, not secrets.yaml";
        succeed = lib.concatStringsSep " && " [
          "SOPS_AGE_KEY_FILE=$HOME/.config/sops/age/keys.txt sops -d --extract '[\"cluster_age_key\"]' secrets.yaml > ../cluster.key"
          "HOME=/nonexistent XDG_CONFIG_HOME=/nonexistent SOPS_AGE_KEY_FILE=../cluster.key sops -d secrets/k8s/pihole-system/pihole-admin.yaml >/dev/null"
          "! HOME=/nonexistent XDG_CONFIG_HOME=/nonexistent SOPS_AGE_KEY_FILE=../cluster.key sops -d secrets.yaml >/dev/null 2>&1"
        ];
      }
    ]
    # One step per secret init is supposed to write (taken from init itself).
    ++ map (key: {
      desc = "secrets.yaml has ${key}";
      succeed = "${decrypt} | grep -cE '^${key}: .' >/dev/null";
    }) tools.init.secretNames
    ++ [
      {
        desc = "init made the cluster's Secrets, encrypted";
        succeed = "grep -q 'ENC\\[' secrets/k8s/pihole-system/pihole-admin.yaml && grep -q mac_only_encrypted .sops.yaml";
      }
      {
        desc = "generated values are set, values from elsewhere are missing";
        succeed = "nixlab-secrets list | grep -E '^pihole_password +generated +set' && nixlab-secrets list | grep -E '^cloudflare_token +external +MISSING'";
      }
      {
        desc = "the WireGuard key pair matches";
        succeed = "export SOPS_AGE_KEY_FILE=$HOME/.config/sops/age/keys.txt; [ \"$(nixlab-secrets get wireguard_server_private_key | wg pubkey)\" = \"$(nixlab-secrets get wireguard_server_public_key)\" ]";
      }
      {
        desc = "set fills a value from stdin, get reads it back";
        succeed = "export SOPS_AGE_KEY_FILE=$HOME/.config/sops/age/keys.txt; printf cf-token | nixlab-secrets set cloudflare_token && [ \"$(nixlab-secrets get cloudflare_token)\" = cf-token ]";
      }
      {
        desc = "set from a pipe keeps a key's final newline (several lines: byte for byte)";
        succeed = "export SOPS_AGE_KEY_FILE=$HOME/.config/sops/age/keys.txt; printf 'k1\\nk2\\n' | nixlab-secrets set cloudflare_token && [ \"$(sops -d secrets/k8s/dns-system/cloudflare-api-token.yaml | yq -r '.stringData[\"api-token\"] + \"x\"')\" = \"$(printf 'k1\\nk2\\nx')\" ]";
      }
      {
        desc = "but one line (echo token | ...) without its newline";
        succeed = "export SOPS_AGE_KEY_FILE=$HOME/.config/sops/age/keys.txt; echo cf-token | nixlab-secrets set cloudflare_token && [ \"$(sops -d secrets/k8s/dns-system/cloudflare-api-token.yaml | yq -r '.stringData[\"api-token\"] + \"x\"')\" = cf-tokenx ]";
      }
      {
        desc = "a database's password is generated (with a database: nixlab.database)";
        succeed = "export SOPS_AGE_KEY_FILE=$HOME/.config/sops/age/keys.txt; ${dbSecrets} sync >/dev/null && [ -n \"$(${dbSecrets} get myapp_myapp-db_password)\" ]";
      }
      {
        desc = "set replaces a nixlab.database's password straight away: the database takes it at its restart";
        succeed = "export SOPS_AGE_KEY_FILE=$HOME/.config/sops/age/keys.txt; before=$(${dbSecrets} get myapp_myapp-db_password); ${dbSecrets} set myapp_myapp-db_password --generate </dev/null >/dev/null 2>err && ! grep -q 'ALTER USER' err && [ \"$(${dbSecrets} get myapp_myapp-db_password)\" != \"$before\" ]";
      }
      {
        desc = "set refuses to replace the password of a database that keeps its own (database) without --force, saying how to change it there";
        succeed = "export SOPS_AGE_KEY_FILE=$HOME/.config/sops/age/keys.txt; before=$(${dbSecrets} get myapp_legacy-db_password); ! ${dbSecrets} set myapp_legacy-db_password --generate </dev/null 2>err && grep -q 'ALTER USER app' err && [ \"$(${dbSecrets} get myapp_legacy-db_password)\" = \"$before\" ]";
      }
      {
        desc = "and replaces it with --force";
        succeed = "export SOPS_AGE_KEY_FILE=$HOME/.config/sops/age/keys.txt; before=$(${dbSecrets} get myapp_legacy-db_password); ${dbSecrets} set myapp_legacy-db_password --generate --force </dev/null >/dev/null && [ \"$(${dbSecrets} get myapp_legacy-db_password)\" != \"$before\" ]";
      }
      {
        desc = "nothing is missing any more";
        succeed = "out=$(nixlab-secrets list); grep -cE '^cloudflare_token +external +set' <<<\"$out\" >/dev/null; [ \"$(grep -c MISSING <<<\"$out\")\" = 0 ]";
      }
      {
        desc = "user_password is a sha512-crypt hash";
        succeed = "${decrypt} | grep -cE '^user_password: .?[$]6[$]' >/dev/null";
      }
      {
        desc = "init chose Renovate for updates (no terminal: the default), and dropped the weekly workflow";
        succeed = "test -f renovate.json5 && test -f .github/workflows/renovate.yml && test -f .github/workflows/renovate-fix.yml && ! test -f .github/workflows/update.yml";
      }
      {
        desc = "re-running init changes nothing";
        succeed = "before=$(find secrets.yaml .sops.yaml vars.nix secrets -type f -exec sha256sum {} +); nixlab-init </dev/null >/dev/null; [[ \"$(find secrets.yaml .sops.yaml vars.nix secrets -type f -exec sha256sum {} +)\" == \"$before\" ]]";
      }

      {
        desc = "add-wg-user prints a config with the next free address";
        succeed = "SOPS_AGE_KEY_FILE=$HOME/.config/sops/age/keys.txt nixlab-add-wg-user carol > carol.txt && grep -q 'Address = 10.0.100.2/32' carol.txt";
      }
      {
        desc = "add-wg-user stored carol's keys (public: the VPN server's Secret; private: secrets.yaml)";
        succeed = "SOPS_AGE_KEY_FILE=$HOME/.config/sops/age/keys.txt sops -d secrets/k8s/wireguard-system/wireguard-secrets.yaml | grep -c '^    carol_wg_public_key: ' >/dev/null && ${decrypt} | grep -c '^carol_wg_private_key: ' >/dev/null";
      }
      {
        desc = "add-wg-user refuses a bad name";
        fail = "nixlab-add-wg-user 'Bad Name' >/dev/null 2>&1";
      }

      {
        desc = "new-app scaffolds an app (offline: tag kept)";
        succeed = "nixlab-new-app whoami docker.io/traefik/whoami:v1.11.0 80 >/dev/null && grep -q 'port = 80;' apps/whoami.nix";
      }
      {
        desc = "new-app refuses a bad name";
        fail = "nixlab-new-app Bad_Name x 80 >/dev/null 2>&1";
      }
      {
        desc = "new-app refuses a reserved name";
        fail = "nixlab-new-app argocd x 80 >/dev/null 2>&1";
      }
      {
        desc = "new-app refuses to overwrite an app";
        fail = "nixlab-new-app whoami x 80 >/dev/null 2>&1";
      }

      # The update tool's version picking (offline, versions given on stdin).
      {
        desc = "update: newest chart version in the same major, pre-releases ignored";
        succeed = "[ \"$(printf '1.2.0\\n1.10.0\\n2.0.0\\n1.11.0-rc.1\\n' | nixlab-update _pick-version 1.2.0 same)\" = 1.10.0 ]";
      }
      {
        desc = "update: a new major version";
        succeed = "[ \"$(printf '1.2.0\\n1.10.0\\n2.0.0\\n' | nixlab-update _pick-version 1.2.0 any)\" = 2.0.0 ]";
      }
      {
        desc = "update: v-prefixed versions, no newer major";
        succeed = "[ \"$(printf 'v1.20.2\\nv1.21.3\\nv2.0.0-alpha.1\\n' | nixlab-update _pick-version v1.20.2 same)\" = v1.21.3 ] && [ -z \"$(printf 'v1.21.3\\n' | nixlab-update _pick-version v1.20.2 any)\" ]";
      }
      {
        desc = "update: up to date prints nothing";
        succeed = "[ -z \"$(printf '1.2.0\\n1.1.0\\n' | nixlab-update _pick-version 1.2.0 same)\" ]";
      }
      {
        desc = "update: a newer image tag of the same shape";
        succeed = "[ \"$(printf '17.11-alpine\\n17.12-alpine\\n18.6-alpine\\n18.6\\n18-alpine\\nlatest\\n' | nixlab-update _newer-tag 17.11-alpine)\" = 18.6-alpine ] && [ \"$(printf 'v3.14.0-alpine\\nv3.14.0\\n3.15.0-alpine\\n' | nixlab-update _newer-tag v3.13.3-alpine)\" = v3.14.0-alpine ]";
      }
      {
        desc = "update: a newer image tag in the same major version, and a new major one apart";
        succeed = lib.concatStringsSep " && " [
          "tags='17.11-alpine\\n17.12-alpine\\n18.6-alpine\\n18.6\\nlatest\\n'"
          "[ \"$(printf \"$tags\" | nixlab-update _newer-tag 17.11-alpine same)\" = 17.12-alpine ]"
          "[ \"$(printf \"$tags\" | nixlab-update _newer-tag 17.11-alpine major)\" = 18.6-alpine ]"
          "[ -z \"$(printf '17.11-alpine\\n17.12-alpine\\n' | nixlab-update _newer-tag 17.11-alpine major)\" ]"
          "[ \"$(printf 'v1.2.0\\nv1.3.0\\nv2.0.0\\n' | nixlab-update _newer-tag v1.2.0 same)\" = v1.3.0 ]"
        ];
      }
      # Nothing to test never passes: an empty list means apply couldn't tell.
      {
        desc = "update: testing an empty list of checks fails";
        fail = "nixlab-update test ' ' 2>/dev/null";
      }
      # A homelab repo's charts/ (one file each, from before pins/): fix
      # moves them into pins/default.nix and their hashes into
      # pins/lock.json, nothing downloaded (the hash comes along).
      {
        desc = "fix: moves charts/ into pins/default.nix and pins/lock.json";
        timeout = 300;
        succeed = lib.concatStringsSep " && " [
          "git init -q upd && cd upd && git config user.email t@t && git config user.name t"
          "mkdir -p charts/r/c helmrepo && echo '{ }' > flake.nix && echo '{ }' > vars.nix"
          "echo '{\"nodes\":{\"root\":{\"inputs\":{}}},\"root\":\"root\"}' > flake.lock"
          "printf 'entries:\\n  c:\\n    - version: 1.0.0\\n    - version: 1.1.0\\n' > helmrepo/index.yaml"
          "printf '{\\n  repo = \"file://%s/helmrepo\";\\n  chart = \"c\";\\n  version = \"1.0.0\";\\n  chartHash = \"sha256-old\";\\n}\\n' \"$PWD\" > charts/r/c/default.nix"
          "git add -A && git commit -qm base"
          "NIX_CONFIG='experimental-features = nix-command' nixlab-fix > ../fix.log 2>&1"
          "! test -e charts && grep -qF '\"r/c\" = {' pins/default.nix && ! grep -q chartHash pins/default.nix && ! grep -q 'chart = ' pins/default.nix"
          "[ \"$(jq -r '.charts[\"r/c\"] | [.chart, .hash, .version] | join(\" \")' pins/lock.json)\" = 'c sha256-old 1.0.0' ]"
          # Again: nothing changes.
          "git add -A && git commit -qm fix && NIX_CONFIG='experimental-features = nix-command' nixlab-fix > ../fix2.log 2>&1 && git diff --quiet"
        ];
      }
      # A chart whose download fails (helm can't pull from a file:// repository,
      # and the sandbox is offline) is skipped, its pin untouched: no new
      # version without its hash.
      {
        desc = "update: a chart that can't be downloaded keeps its pin";
        timeout = 300;
        succeed = lib.concatStringsSep " && " [
          "cd upd"
          "NIX_CONFIG='experimental-features = nix-command' nixlab-update list > ../list.json 2>/dev/null && grep -q chart:r/c ../list.json"
          "NIX_CONFIG='experimental-features = nix-command' nixlab-update all > ../all.log 2>&1 && grep -q \"couldn't download chart c 1.1.0\" ../all.log"
          "git diff --quiet HEAD -- pins && grep -q 'version = \"1.0.0\"' pins/default.nix"
        ];
      }
      # A chart's new version without its hash (Renovate's change): fix
      # downloads it, and one it can't leaves pins/lock.json as it was and
      # fails.
      {
        desc = "fix: a chart it can't download fails it, its lock untouched";
        timeout = 300;
        succeed = lib.concatStringsSep " && " [
          "cd upd && sed -i 's/1\\.0\\.0/1.1.0/' pins/default.nix"
          "! NIX_CONFIG='experimental-features = nix-command' nixlab-fix > ../fix3.log 2>&1 && grep -q \"couldn't download chart c 1.1.0\" ../fix3.log"
          "git diff --quiet HEAD -- pins/lock.json && git checkout -q -- pins"
        ];
      }
      # An update marks the VM tests whose preloaded images it changes
      # (pins/lock.json vmTests, as `nix run .#fix` writes them after the
      # bump), by digest, and no others: an image's new digest or tag in
      # pins/default.nix, a chart's image (one group, or two that share it),
      # a test's fixture. Nothing changed marks nothing.
      {
        desc = "update: an image bump marks the VM tests that preload it, and no others";
        succeed = lib.concatStringsSep " && " [
          "git init -q imgs && cd imgs && git config user.email t@t && git config user.name t && mkdir pins && touch flake.nix vars.nix"
          "d() { printf 'sha256:%064d' $1; }"
          "server=docker.io/vaultwarden/server alpine=docker.io/library/alpine volsync=quay.io/backube/volsync curl=docker.io/curlimages/curl traefik=docker.io/library/traefik"
          "jq -n --arg a \"$server:1.35.0@$(d 1)\" --arg b \"$alpine:3.22@$(d 2)\" --arg c \"$volsync:0.17.0@$(d 3)\" --arg d \"$curl:latest@$(d 4)\" --arg e \"$traefik:v3.8.1@$(d 5)\" '{vmTests: {\"vm-catalog-vaultwarden\": {server: $a, alpine: $b, volsync: $c}, \"vm-app-backups\": {alpine: $b, volsync: $c}, \"vm-single\": {curl: $d, traefik: $e}, \"vm-gateway\": {traefik: $e}}}' > pins/lock.json"
          "git add -A && git commit -qm base"
          "[ -z \"$(nixlab-update _image-tests HEAD)\" ]"
          # pins/default.nix: an image's new digest, then its new tag.
          "sed -i \"s/$(d 1)/$(d 6)/\" pins/lock.json && [ \"$(nixlab-update _image-tests HEAD)\" = vm-catalog-vaultwarden ] && git checkout -q ."
          "sed -i \"s/1.35.0@$(d 1)/1.36.0@$(d 6)/\" pins/lock.json && [ \"$(nixlab-update _image-tests HEAD)\" = vm-catalog-vaultwarden ] && git checkout -q ."
          # A chart's image: in one group, in two.
          "sed -i \"s/$(d 4)/$(d 7)/\" pins/lock.json && [ \"$(nixlab-update _image-tests HEAD)\" = vm-single ] && git checkout -q ."
          "sed -i \"s/$(d 5)/$(d 8)/\" pins/lock.json && [ \"$(nixlab-update _image-tests HEAD | tr '\\n' ' ')\" = 'vm-gateway vm-single ' ] && git checkout -q ."
          # A test's fixture, in two groups.
          "sed -i \"s/3.22@$(d 2)/3.23@$(d 9)/\" pins/lock.json && [ \"$(nixlab-update _image-tests HEAD | tr '\\n' ' ')\" = 'vm-app-backups vm-catalog-vaultwarden ' ] && git checkout -q ."
        ];
      }
      # Landing: each update is cherry-picked onto main; pins/lock.json
      # conflicts are fine (regenerated afterwards), any other conflict skips
      # the update.
      {
        desc = "update: landing cherry-picks updates, a conflicting one is skipped cleanly";
        succeed = lib.concatStringsSep " && " [
          "git init -q land && cd land && git config user.email t@t && git config user.name t"
          "mkdir -p pins && echo 1 > pins/lock.json && echo 1 > a && echo 1 > b && touch flake.nix vars.nix && git add -A && git commit -qm base"
          "git checkout -qb one && echo 2 > pins/lock.json && echo 2 > a && git commit -qam one"
          "base=$(git rev-list --max-parents=0 HEAD) && git checkout -qb two $base && echo 3 > pins/lock.json && echo 2 > b && git commit -qam two"
          "git checkout -qb three $base && echo 9 > a && git commit -qam three"
          "git checkout -qb landing $base && nixlab-update _cherry-pick one && nixlab-update _cherry-pick two"
          "[ \"$(cat a b)\" = \"$(printf '2\\n2')\" ]"
          "! nixlab-update _cherry-pick three && git diff --quiet && git diff --cached --quiet && [ \"$(cat a)\" = 2 ]"
          "[ \"$(git rev-list --count HEAD)\" = 3 ]"
        ];
      }

      # One update per app: a chart's bump and its image's new digest are one
      # update (merged by itself when its tests pass), its new major version
      # another (never merged by itself); an image nobody owns is updates of
      # its own (its digest, its new tag), and so is a flake input.
      {
        desc = "update: one update per app, majors and new tags apart, nobody's pins on their own";
        succeed = lib.concatStringsSep " && " [
          "git init -q grp && cd grp && touch flake.nix vars.nix && mkdir pins && cp ${groupPins} pins/default.nix"
          "NIX_CONFIG='experimental-features = nix-command' nixlab-update _group < ${groupParts} > ../units.json"
          (unitIs "update:platform/longhorn" ''.automerge and (.parts | sort) == ["chart-image:longhornio-longhorn-ui", "chart:longhorn/longhorn"] and (.title | startswith("platform/longhorn: "))'')
          (unitIs "major:platform/longhorn" ''(.automerge | not) and .parts == ["chart-major:longhorn/longhorn"]'')
          (unitIs "image:docker.io/me/mine:1" ''.automerge and .parts == ["image:docker.io/me/mine:1"] and .title == "image docker.io/me/mine:1 (new digest)"'')
          (unitIs "image-tag:docker.io/me/mine:1" "(.automerge | not)")
          (unitIs "input:nixpkgs" ".automerge")
          "[ \"$(jq length ../units.json)\" = 5 ]"
        ];
      }
      # fix writes Renovate's groups into renovate.json5 (between the markers,
      # leaving your own rules), the same groups; again, nothing changes; a
      # config without packageRules gets them.
      {
        desc = "fix: Renovate's groups in renovate.json5, from the same ownership";
        succeed = lib.concatStringsSep " && " [
          "cd grp && cp ${renovateWithMarkers} renovate.json5 && chmod u+w renovate.json5"
          "NIX_CONFIG='experimental-features = nix-command' nixlab-update _renovate-groups 2>/dev/null"
          "grep -qF 'groupSlug: \"platform-longhorn\",' renovate.json5"
          "grep -qF 'matchDepNames: [\"docker.io/longhornio/longhorn-ui\", \"longhorn\"],' renovate.json5"
          "grep -qF 'groupSlug: \"platform-longhorn-new-versions\",' renovate.json5"
          "! grep -q 'me/mine' renovate.json5 && grep -qF 'matchPackageNames: [\"mine\"]' renovate.json5"
          "cp renovate.json5 ../once.json5 && NIX_CONFIG='experimental-features = nix-command' nixlab-update _renovate-groups 2>/dev/null && cmp renovate.json5 ../once.json5"
          "cp ${renovateBare} renovate.json5 && chmod u+w renovate.json5 && NIX_CONFIG='experimental-features = nix-command' nixlab-update _renovate-groups 2>/dev/null"
          "grep -q '^  packageRules: \\[$' renovate.json5 && grep -qF 'groupSlug: \"platform-longhorn\",' renovate.json5 && tail -1 renovate.json5 | grep -qx '}'"
        ];
      }

      {
        desc = "wake: lists the nodes it can wake when called without one";
        succeed = "rc=0; nixlab-wake 2>err.txt || rc=$?; [ $rc = 2 ] && grep -c 'usage' err.txt >/dev/null";
      }
      {
        desc = "wake: refuses an unknown node (a node without wakeOnLan: tests/unit/tools.nix, node-names)";
        succeed = "if nixlab-wake nosuchnode 2>err.txt; then exit 1; fi; grep -c 'nosuchnode: no wakeOnLan' err.txt >/dev/null";
      }
    ];
  };
}
