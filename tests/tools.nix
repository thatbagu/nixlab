# The `nix run` helpers, run for real in the build sandbox against a copy of
# the repo (throwaway $HOME, no network): init must produce working, complete,
# encrypted secrets and be idempotent; add-wg-user must store keys and print
# the right config; new-app must scaffold and refuse bad names.
{
  pkgs,
  tools,
  # The same tools for a repo whose settings are vars.toml or vars.yaml.
  formatTools,
  # The same, knowing a database's password too (nixlab.database).
  databaseTools,
  testLib,
}:

let
  inherit (pkgs) lib;
  decrypt = "SOPS_AGE_KEY_FILE=$HOME/.config/sops/age/keys.txt sops -d secrets.yaml";
  # A fresh copy of the template, in git, in ../<dir>.
  fresh =
    dir:
    "cp -r ${../template} ../${dir} && chmod -R u+w ../${dir} && cd ../${dir} && git init -q && git add -A";
  init = env: "printf 'pw-test-1\\npw-test-1\\n' | ${env} nixlab-init";
  # The settings in vars.toml or vars.yaml, read as mkFlake reads them
  # (lib/build/vars-file.nix): Nix's TOML reader; yq's JSON.
  readToml = "builtins.fromTOML (builtins.readFile ./vars.toml)";
  readYaml = "builtins.fromJSON (builtins.readFile ./vars.json)";
  # The template's settings, but for the SSH key init writes.
  sameAsTemplate =
    read:
    "[ \"$(nix-instantiate --eval -E 'removeAttrs (${read}) [ \"clusterSshKey\" ] == removeAttrs (import ${../template/vars.nix}) [ \"clusterSshKey\" ]')\" = true ]";
  isClusterKey =
    read:
    "[ \"$(nix-instantiate --eval --json -E '(${read}).clusterSshKey')\" = \"\\\"$(cat $HOME/.ssh/nixlab-cluster.pub)\\\"\" ]";
  dbSecrets = lib.getExe databaseTools.secrets;
  recordingSsh = pkgs.writeShellScriptBin "fake-ssh" ''echo "$@" >> "$HOME/ssh.log"; cat >/dev/null'';
  fakeInstall = pkgs.writeShellScriptBin "fake-install" ''echo "install $*" > "$HOME/install.log"'';
in
testLib.mkSandboxTest {
  name = "tools";
  runtimeInputs =
    (lib.attrValues tools)
    ++ (with pkgs; [
      sops
      git
      yq-go
      wireguard-tools
      nix
    ]);
  setup = ''
    # A homelab repo, as `nix flake init -t nixlab` creates it.
    cp -r ${../template} repo && chmod -R u+w repo && cd repo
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
        "cp -r ${../template} ../simple && chmod -R u+w ../simple && cd ../simple"
        "printf 'pw-test-1\\npw-test-1\\n' | NIXLAB_SHAPE=simple nixlab-init >/dev/null"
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
        "cp -r ${../template} ../simple2 && chmod -R u+w ../simple2 && cd ../simple2"
        "printf 'pw-test-1\\npw-test-1\\n' | NIXLAB_SHAPE=simple nixlab-init > out 2>&1"
        "grep -q \"couldn't evaluate your repo with the new settings\" out"
      ];
    }
    {
      desc = "NIXLAB_SHAPE=single: one machine, with Kubernetes";
      succeed = lib.concatStringsSep " && " [
        "cp -r ${../template} ../single && chmod -R u+w ../single && cd ../single"
        "printf 'pw-test-1\\npw-test-1\\n' | NIXLAB_SHAPE=single nixlab-init >/dev/null"
        "grep -q '^  profile = \"single\";' vars.nix && ! grep -q 'kubernetes.enable' vars.nix"
      ];
    }
    # The settings in TOML or YAML: init --format moves vars.nix there.
    {
      desc = "init --format toml: vars.toml, the template's settings, and no vars.nix";
      succeed = lib.concatStringsSep " && " [
        (fresh "toml")
        "${init ""} --format toml >/dev/null"
        "test -f vars.toml && ! test -f vars.nix"
        "head -1 vars.toml | grep -c '^# nixlab settings, in TOML' >/dev/null"
        (sameAsTemplate readToml)
        (isClusterKey readToml)
        "git ls-files --error-unmatch vars.toml >/dev/null && ! git ls-files --error-unmatch vars.nix >/dev/null 2>&1"
        "[ \"$(nix-instantiate --eval -E '(import ${../lib/build/vars-file.nix} { pkgs = null; }).find ./.')\" = '\"vars.toml\"' ]"
      ];
    }
    {
      desc = "NIXLAB_FORMAT=yaml: vars.yaml, the template's settings, and no vars.nix";
      succeed = lib.concatStringsSep " && " [
        (fresh "yaml")
        "${init "NIXLAB_FORMAT=yaml"} >/dev/null"
        "test -f vars.yaml && ! test -f vars.nix"
        "head -1 vars.yaml | grep -c '^# nixlab settings, in YAML' >/dev/null"
        "yq -o json . vars.yaml > vars.json"
        (sameAsTemplate readYaml)
        (isClusterKey readYaml)
      ];
    }
    {
      desc = "a bad --format is refused, and vars.nix stays";
      succeed = "${fresh "badformat"} && ! nixlab-init --format json </dev/null >/dev/null 2>&1 && test -f vars.nix";
    }
    {
      desc = "TOML: init writes clusterSshKey and the lab's shape, comments kept";
      succeed = lib.concatStringsSep " && " [
        "cp -r ../toml ../toml2 && cd ../toml2"
        "sed -i 's|^clusterSshKey = .*|clusterSshKey = \"ssh-ed25519 REPLACE_WITH_YOUR_PUBLIC_KEY x\"|' vars.toml"
        "${formatTools.toml.init}/bin/nixlab-init </dev/null >/dev/null"
        (isClusterKey readToml)
        "NIXLAB_SHAPE=simple ${formatTools.toml.init}/bin/nixlab-init </dev/null >/dev/null"
        "[ \"$(nix-instantiate --eval -E 'let v = ${readToml}; in v.profile == \"single\" && v.kubernetes.enable == false')\" = true ]"
        "head -1 vars.toml | grep -c '^# nixlab settings' >/dev/null"
      ];
    }
    {
      desc = "YAML: init writes clusterSshKey and the lab's shape, comments kept";
      succeed = lib.concatStringsSep " && " [
        "cp -r ../yaml ../yaml2 && cd ../yaml2"
        "yq -i '.clusterSshKey = \"ssh-ed25519 REPLACE_WITH_YOUR_PUBLIC_KEY x\"' vars.yaml"
        "${formatTools.yaml.init}/bin/nixlab-init </dev/null >/dev/null"
        "yq -o json . vars.yaml > vars.json"
        (isClusterKey readYaml)
        "NIXLAB_SHAPE=single ${formatTools.yaml.init}/bin/nixlab-init </dev/null >/dev/null"
        "[ \"$(yq '.profile' vars.yaml)\" = single ] && [ \"$(yq '.kubernetes' vars.yaml)\" = null ]"
        "head -1 vars.yaml | grep -c '^# nixlab settings' >/dev/null"
      ];
    }
    {
      desc = "YAML: add-node adds the node, replace-node swaps it (other settings kept)";
      succeed = lib.concatStringsSep " && " [
        "cd ../yaml"
        "export NIXLAB_INSTALL=${fakeInstall}/bin/fake-install"
        "${formatTools.yaml.add-node}/bin/nixlab-add-node box root@192.168.1.30 --master --yes >/dev/null"
        "${formatTools.yaml.add-node}/bin/nixlab-add-node w1 root@192.168.1.40 --yes >/dev/null"
        "[ \"$(yq -o json -I0 '.nodes.w1' vars.yaml)\" = '{\"hostname\":\"w1\",\"master\":false,\"disk\":\"/dev/sda\",\"tags\":[\"homelab\",\"worker\"],\"address\":\"192.168.1.40\"}' ]"
        "yq -i '.nodes.w1.encrypt = true' vars.yaml"
        "NIXLAB_SSH=${recordingSsh}/bin/fake-ssh ${formatTools.yaml.replace-node}/bin/nixlab-replace-node w1 w2 root@192.168.1.41 --yes --no-wait >/dev/null"
        "[ \"$(yq -o json -I0 '.nodes.w2' vars.yaml)\" = '{\"hostname\":\"w2\",\"master\":false,\"disk\":\"/dev/sda\",\"tags\":[\"homelab\",\"worker\"],\"address\":\"192.168.1.41\",\"encrypt\":true}' ]"
        "[ \"$(yq '.nodes.w1' vars.yaml)\" = null ] && [ \"$(yq '.nodes.box.master' vars.yaml)\" = true ]"
        "head -1 vars.yaml | grep -c '^# nixlab settings' >/dev/null"
      ];
    }
    {
      desc = "add-wg-user prints the entry in the settings' format";
      succeed = lib.concatStringsSep " && " [
        "cd ../yaml && export SOPS_AGE_KEY_FILE=$HOME/.config/sops/age/keys.txt"
        "${formatTools.yaml.add-wg-user}/bin/nixlab-add-wg-user dave > dave.txt"
        "sed -n '/^  dave:/,/^$/p' dave.txt | sed '1i wireguardUsers:' | yq -e '.wireguardUsers.dave.ip == \"10.0.100.2\"' >/dev/null"
        "cd ../toml && ${formatTools.toml.add-wg-user}/bin/nixlab-add-wg-user erin > erin.txt"
        "grep -c '^\\[wireguardUsers.erin\\]$' erin.txt >/dev/null"
      ];
    }
    {
      desc = "a bad NIXLAB_SHAPE is refused";
      fail = "cp -r ${../template} ../bad && chmod -R u+w ../bad && cd ../bad && NIXLAB_SHAPE=nope nixlab-init </dev/null >/dev/null 2>&1";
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
      desc = "set refuses to replace a database's password without --force (the database keeps the old one), saying how to change it there";
      succeed = "export SOPS_AGE_KEY_FILE=$HOME/.config/sops/age/keys.txt; before=$(${dbSecrets} get myapp_myapp-db_password); ! ${dbSecrets} set myapp_myapp-db_password --generate </dev/null 2>err && grep -q 'ALTER USER app' err && [ \"$(${dbSecrets} get myapp_myapp-db_password)\" = \"$before\" ]";
    }
    {
      desc = "and replaces it with --force";
      succeed = "export SOPS_AGE_KEY_FILE=$HOME/.config/sops/age/keys.txt; before=$(${dbSecrets} get myapp_myapp-db_password); ${dbSecrets} set myapp_myapp-db_password --generate --force </dev/null >/dev/null && [ \"$(${dbSecrets} get myapp_myapp-db_password)\" != \"$before\" ]";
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
      succeed = "test -f renovate.json5 && test -f .github/workflows/renovate.yml && ! test -f .github/workflows/update.yml";
    }
    {
      desc = "migrate keeps a value's trailing newline (an SSH key needs it)";
      succeed = lib.concatStringsSep " && " [
        "export SOPS_AGE_KEY_FILE=$HOME/.config/sops/age/keys.txt"
        "cp secrets.yaml secrets.yaml.bak && cp -r secrets secrets.bak"
        "sops set secrets.yaml '[\"cloudflare_token\"]' '\"line1\\nline2\\n\"'"
        "rm secrets/k8s/dns-system/cloudflare-api-token.yaml"
        "nixlab-secrets migrate </dev/null >/dev/null"
        "[ \"$(sops -d secrets/k8s/dns-system/cloudflare-api-token.yaml | yq -r '.stringData[\"api-token\"] + \"x\"')\" = \"$(printf 'line1\\nline2\\nx')\" ]"
        "rm -rf secrets && mv secrets.bak secrets && mv secrets.yaml.bak secrets.yaml"
      ];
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
    # Nothing to test never passes: an empty list means apply couldn't tell.
    {
      desc = "update: testing an empty list of checks fails";
      fail = "nixlab-update test ' ' 2>/dev/null";
    }
    # A chart whose download fails (helm can't pull from a file:// repository,
    # and the sandbox is offline) is skipped, its pin untouched: no new
    # version with an empty chartHash.
    {
      desc = "update: a chart that can't be downloaded keeps its pin";
      timeout = 300;
      succeed = lib.concatStringsSep " && " [
        "git init -q upd && cd upd && git config user.email t@t && git config user.name t"
        "mkdir -p charts/r/c helmrepo && touch flake.nix vars.nix"
        "echo '{\"nodes\":{\"root\":{\"inputs\":{}}},\"root\":\"root\"}' > flake.lock"
        "printf 'entries:\\n  c:\\n    - version: 1.0.0\\n    - version: 1.1.0\\n' > helmrepo/index.yaml"
        "printf '{\\n  repo = \"file://%s/helmrepo\";\\n  chart = \"c\";\\n  version = \"1.0.0\";\\n  chartHash = \"sha256-old\";\\n}\\n' \"$PWD\" > charts/r/c/default.nix"
        "git add -A && git commit -qm base"
        "NIX_CONFIG='experimental-features = nix-command' nixlab-update list > ../list.json 2>/dev/null && grep -q chart:r/c ../list.json"
        "NIX_CONFIG='experimental-features = nix-command' nixlab-update all > ../all.log 2>&1 && grep -q \"couldn't download chart c 1.1.0\" ../all.log"
        "git diff --quiet HEAD -- charts && grep -q 'chartHash = \"sha256-old\"' charts/r/c/default.nix"
      ];
    }
    # Landing: each update is cherry-picked onto main; images.json conflicts
    # are fine (regenerated afterwards), any other conflict skips the update.
    {
      desc = "update: landing cherry-picks updates, a conflicting one is skipped cleanly";
      succeed = lib.concatStringsSep " && " [
        "git init -q land && cd land && git config user.email t@t && git config user.name t"
        "mkdir -p tests/vm && echo 1 > tests/vm/images.json && echo 1 > a && echo 1 > b && touch flake.nix vars.nix && git add -A && git commit -qm base"
        "git checkout -qb one && echo 2 > tests/vm/images.json && echo 2 > a && git commit -qam one"
        "base=$(git rev-list --max-parents=0 HEAD) && git checkout -qb two $base && echo 3 > tests/vm/images.json && echo 2 > b && git commit -qam two"
        "git checkout -qb three $base && echo 9 > a && git commit -qam three"
        "git checkout -qb landing $base && nixlab-update _cherry-pick one && nixlab-update _cherry-pick two"
        "[ \"$(cat a b)\" = \"$(printf '2\\n2')\" ]"
        "! nixlab-update _cherry-pick three && git diff --quiet && git diff --cached --quiet && [ \"$(cat a)\" = 2 ]"
        "[ \"$(git rev-list --count HEAD)\" = 3 ]"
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
}
