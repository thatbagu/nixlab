# Generated Secrets fill themselves in: the render workflow (and `nixlab
# secrets sync --generated-only`) generates what needs nobody, with no
# private key, into Secret files that don't exist yet; the render says what
# each missing key takes; Dex's copy of a client's secret is a file of its
# own, so a new SSO client is new files only.
{
  expect,
  is,
  lib,
  mkNixlab,
  mkTools,
  object,
  pkgs,
  testLabArgs,
  testLib,
  variants,
}:

let
  # The unit tests' Secret files with one change.
  changed =
    f:
    pkgs.runCommand "secrets-k8s" {
      nativeBuildInputs = [ pkgs.yq-go ];
    } "cp -r ${../secrets/k8s} $out; chmod -R u+w $out; cd $out; ${f}";
  labWith =
    overrides: f:
    mkNixlab (
      testLabArgs { inherit overrides; }
      // {
        secretsDir = changed f;
      }
    );
  errorsOf = lab: lab.nixidyEnv.config.nixlab.secrets.errors;
  says = lab: text: lib.any (lib.hasInfix text) (errorsOf lab);

  noPihole = labWith { } "rm pihole-system/pihole-admin.yaml dns-system/externaldns-pihole.yaml";
  onePihole = labWith { } "rm pihole-system/pihole-admin.yaml";
  keyGone = labWith { } "yq -i 'del(.stringData.password)' pihole-system/pihole-admin.yaml";
  noCloudflare = labWith { } "rm dns-system/cloudflare-api-token.yaml";

  # Single sign-on, with grafana's client new (not in wireguard-secrets).
  ssoNew = labWith variants.sso.overrides ''
    yq -i 'del(.stringData."sso-grafana-client-secret")' wireguard-system/wireguard-secrets.yaml
    printf 'apiVersion: v1\nkind: Secret\nmetadata:\n  name: dex-client-grafana\n  namespace: wireguard-system\nstringData:\n  client-secret: test\n' > wireguard-system/dex-client-grafana.yaml
  '';
  ssoNewMissing = labWith variants.sso.overrides ''
    yq -i 'del(.stringData."sso-grafana-client-secret")' wireguard-system/wireguard-secrets.yaml
  '';
  ssoNewBoth = labWith variants.sso.overrides ''
    yq -i 'del(.stringData."sso-grafana-client-secret")' wireguard-system/wireguard-secrets.yaml
    rm grafana/sso-grafana.yaml
  '';
  ssoLegacy = labWith variants.sso.overrides "true";
  dexEnv =
    lab: name:
    lib.findFirst (e: e.name == name) null
      (lib.findFirst (c: c.name == "dex") null
        (object lab "wireguard" "Deployment" "wireguard").spec.template.spec.containers
      ).env;

  # A hand-made config for the tool: a new Secret with a generated and an
  # external value; one that exists, missing a generated key; a value set in
  # the one that exists and wanted in a new one; a WireGuard key pair and a
  # default, in a new one.
  secret = file: keys: {
    inherit file keys;
    namespace = lib.head (lib.splitString "/" file);
    secretName = lib.last (lib.splitString "/" file);
    shared = false;
    nodeOnly = false;
    literals = { };
    legacy = { };
  };
  use = file: key: { inherit file key; };
  tools = mkTools {
    vars = import ../../template/vars.nix;
    secretsData = {
      declared = [
        (secret "app/new" [
          "pw"
          "token"
        ])
        (secret "app/existing" [
          "a"
          "b"
          "s"
        ])
        (secret "app/other" [ "s" ])
        (secret "vpn/wg" [
          "priv"
          "pub"
          "endpoint"
        ])
      ];
      values = {
        app_pw = {
          source = {
            generate = "hex";
            length = 16;
          };
          uses = [ (use "app/new" "pw") ];
        };
        app_token = {
          source.external = "the app's API token, from its settings page";
          uses = [ (use "app/new" "token") ];
        };
        app_a = {
          source = {
            generate = "hex";
            length = 8;
          };
          uses = [ (use "app/existing" "a") ];
        };
        app_b = {
          source = {
            generate = "hex";
            length = 8;
          };
          uses = [ (use "app/existing" "b") ];
        };
        app_shared = {
          source = {
            generate = "hex";
            length = 8;
          };
          uses = [
            (use "app/existing" "s")
            (use "app/other" "s")
          ];
        };
        wg_priv = {
          source = {
            generate = "wireguard";
            pair = "wg";
            half = "private";
          };
          uses = [ (use "vpn/wg" "priv") ];
        };
        wg_pub = {
          source = {
            generate = "wireguard";
            pair = "wg";
            half = "public";
          };
          uses = [ (use "vpn/wg" "pub") ];
        };
        wg_endpoint = {
          source.default = "vpn.example.org";
          uses = [ (use "vpn/wg" "endpoint") ];
        };
      };
    };
  };
  secretsTool = lib.getExe tools.secrets;
  owner = "HOME=/nonexistent XDG_CONFIG_HOME=/nonexistent SOPS_AGE_KEY_FILE=../owner.key";
  dec = file: "${owner} sops -d secrets/k8s/${file}.yaml";
  sums = "find secrets -type f -exec sha256sum {} + | sort";

  # The template's workflows, as data.
  workflow =
    name:
    lib.importJSON (
      pkgs.runCommand "${name}.json" {
        nativeBuildInputs = [ pkgs.yq-go ];
      } "yq -o json ${../../template/.github/workflows}/${name}.yml > $out"
    );
  stepIndex =
    steps: pred:
    let
      i = lib.findFirst (n: pred (lib.elemAt steps n)) null (lib.range 0 (lib.length steps - 1));
    in
    if i == null then 999 else i;
  render = workflow "k8s-render";
  renderSteps = render.jobs.render.steps;
  ci = workflow "ci";
  ciSteps = ci.jobs.check.steps;
  generateStep = lib.findFirst (s: (s.id or null) == "generate") { } renderSteps;
in
{
  # What the render says about a missing key: what it takes.
  secrets-generate-missing = expect "secrets-generate-missing" [
    (is
      (
        says noPihole "pihole-system/pihole-admin.yaml: missing (the Secret pihole-system/pihole-admin); password: generated on your next push to main (the render workflow), or now: nixlab secrets sync"
        && says noPihole "dns-system/externaldns-pihole.yaml: missing (the Secret dns-system/externaldns-pihole); password: generated on your next push"
        && lib.length (errorsOf noPihole) == 2
      )
      "a generated value nobody has yet, for files that don't exist: generated on the next push (or sync), one line each"
    )
    (is (says onePihole "pihole-system/pihole-admin.yaml: missing key password, generated (pihole_password), which only your age key can add (the value is in another Secret already): run nixlab secrets sync") "a generated value set in another Secret already: only sync can copy it")
    (is (says keyGone "pihole-system/pihole-admin.yaml: missing key password, generated (pihole_password), which only your age key can add (the file exists already): run nixlab secrets sync") "a generated value for a file that exists: only sync can add it")
    (is (
      says noCloudflare "dns-system/cloudflare-api-token.yaml: missing key api-token: a Cloudflare API token with Zone:DNS:Edit"
      && says noCloudflare "Set it: nixlab secrets set cloudflare_token"
    ) "a value from elsewhere stays an error, with its hint and the command")
    (is (
      !(builtins.tryEval noPihole.nixidyEnv.environmentPackage.drvPath).success
    ) "a missing generated key still stops the render (the workflow generates it first)")
  ];

  # Dex's copy of a client's secret: its own Secret for a new client, where
  # it is for one from before.
  secrets-generate-dex = expect "secrets-generate-dex" [
    (is
      (
        dexEnv ssoNew "SSO_GRAFANA_CLIENT_SECRET" == {
          name = "SSO_GRAFANA_CLIENT_SECRET";
          valueFrom.secretKeyRef = {
            name = "dex-client-grafana";
            key = "client-secret";
          };
        }
        && errorsOf ssoNew == [ ]
      )
      "a new client: Dex reads its secret from dex-client-<id> (key client-secret), in the VPN's namespace"
    )
    (is (
      (dexEnv ssoLegacy "SSO_GRAFANA_CLIENT_SECRET").valueFrom.secretKeyRef == {
        name = "wireguard-secrets";
        key = "sso-grafana-client-secret";
      }
      && ssoLegacy.nixidyEnv.config.nixlab.sso.dexSecrets.grafana.name == "wireguard-secrets"
    ) "a client from before (its key in wireguard-secrets): left where it is")
    (is (
      lib.length ssoNew.nixidyEnv.config.nixlab.secrets.values.sso_grafana_client_secret.uses == 2
      && lib.elem {
        file = "wireguard-system/dex-client-grafana";
        key = "client-secret";
      } ssoNew.nixidyEnv.config.nixlab.secrets.values.sso_grafana_client_secret.uses
    ) "one value, in the app's Secret and Dex's")
    (is (
      errorsOf ssoNewBoth == [
        "secrets/k8s/grafana/sso-grafana.yaml: missing (the Secret grafana/sso-grafana); client-secret: generated on your next push to main (the render workflow), or now: nixlab secrets sync"
        "secrets/k8s/wireguard-system/dex-client-grafana.yaml: missing (the Secret wireguard-system/dex-client-grafana); client-secret: generated on your next push to main (the render workflow), or now: nixlab secrets sync"
      ]
    ) "turning a client on: two new files, both generated on the next push")
    (is (says ssoNewMissing "the value is in another Secret already") "Dex's file missing while the app's has the value: sync copies it")
  ];

  # The generator, for real (age, sops) in the sandbox, with no private key.
  tool-secrets-generate = testLib.mkSandboxTest {
    name = "secrets-generate";
    runtimeInputs = [
      tools.secrets
    ]
    ++ (with pkgs; [
      age
      sops
      yq-go
      wireguard-tools
      coreutils
    ]);
    setup = ''
      mkdir repo && cd repo && touch flake.nix vars.nix
      age-keygen -o ../owner.key 2>/dev/null
      pub=$(age-keygen -y ../owner.key)
      printf 'creation_rules:\n  - path_regex: secrets/k8s/.*\\.yaml$\n    unencrypted_regex: ^(apiVersion|kind|metadata|type)$\n    mac_only_encrypted: true\n    key_groups:\n      - age:\n          - %s\n' "$pub" > .sops.yaml
      mkdir -p secrets/k8s/app
      printf 'apiVersion: v1\nkind: Secret\nmetadata:\n  name: existing\n  namespace: app\nstringData:\n  a: keep-a\n  s: shared-value\n' > secrets/k8s/app/existing.yaml
      sops -e -i secrets/k8s/app/existing.yaml
      sha256sum secrets/k8s/app/existing.yaml > ../existing.sum
      # No private key anywhere the tool looks.
      unset SOPS_AGE_KEY SOPS_AGE_KEY_FILE
    '';
    steps = [
      {
        desc = "it runs with no private key";
        succeed = "${secretsTool} sync --generated-only > ../out 2>&1 || { cat ../out >&2; false; }";
      }
      {
        desc = "a new Secret: made, encrypted, its metadata right, its generated value set (32 hex characters)";
        succeed = lib.concatStringsSep " && " [
          "grep -c 'pw: ENC\\[' secrets/k8s/app/new.yaml >/dev/null"
          "[ \"$(${dec "app/new"} | yq -r .metadata.name)\" = new ] && [ \"$(${dec "app/new"} | yq -r .metadata.namespace)\" = app ]"
          "${dec "app/new"} | yq -r .stringData.pw | grep -xE '[0-9a-f]{32}' >/dev/null"
          "grep -c 'mac_only_encrypted: true' secrets/k8s/app/new.yaml >/dev/null"
        ];
      }
      {
        desc = "the value from elsewhere isn't touched: not in the file, listed with its hint";
        succeed = "[ \"$(${dec "app/new"} | yq '.stringData | has(\"token\")')\" = false ] && grep -A1 'app_token' ../out | grep -c 'its settings page' >/dev/null && grep -c 'nixlab secrets set app_token' ../out >/dev/null";
      }
      {
        desc = "both halves of the WireGuard key pair, matching, and the default";
        succeed = "[ \"$(${dec "vpn/wg"} | yq -r .stringData.priv | wg pubkey)\" = \"$(${dec "vpn/wg"} | yq -r .stringData.pub)\" ] && [ \"$(${dec "vpn/wg"} | yq -r .stringData.endpoint)\" = vpn.example.org ]";
      }
      {
        desc = "a file that exists is left alone; its missing generated key is listed for sync";
        succeed = "sha256sum -c ../existing.sum >/dev/null && grep -A20 'only your key can add' ../out | grep -cE '^  app_b +in app/existing' >/dev/null";
      }
      {
        desc = "a value set in another Secret isn't generated anew: the new file isn't made, sync is asked for";
        succeed = "[ ! -e secrets/k8s/app/other.yaml ] && grep -A20 'only your key can add' ../out | grep -cE '^  app_shared ' >/dev/null";
      }
      {
        desc = "no value reaches the output";
        succeed = "for v in $(${dec "app/new"} | yq -r .stringData.pw) $(${dec "vpn/wg"} | yq -r '.stringData.priv, .stringData.pub'); do ! grep -qF \"$v\" ../out || exit 1; done";
      }
      {
        desc = "the files it makes are its user's only (umask 077)";
        succeed = "[ \"$(stat -c %a secrets/k8s/app/new.yaml)\" = 600 ]";
      }
      {
        desc = "twice-run safe: a second run changes nothing, says so";
        succeed = "before=$(${sums}); ${secretsTool} sync --generated-only > ../out2 2>&1 && [ \"$(${sums})\" = \"$before\" ] && grep -c 'nothing to generate' ../out2 >/dev/null";
      }
      {
        desc = "sync on the workstation (with the key) finishes the job: copies the shared value, adds the missing key, keeps what CI made";
        succeed = lib.concatStringsSep " && " [
          "pw=$(${dec "app/new"} | yq -r .stringData.pw)"
          "SOPS_AGE_KEY_FILE=../owner.key ${secretsTool} sync </dev/null >/dev/null"
          "[ \"$(${dec "app/other"} | yq -r .stringData.s)\" = shared-value ]"
          "${dec "app/existing"} | yq -r .stringData.b | grep -xE '[0-9a-f]{16}' >/dev/null"
          "[ \"$(${dec "app/existing"} | yq -r .stringData.a)\" = keep-a ]"
          "[ \"$(${dec "app/new"} | yq -r .stringData.pw)\" = \"$pw\" ]"
        ];
      }
      {
        desc = "no secrets/k8s/ yet (before init): nothing generated, no error";
        succeed = "mkdir ../fresh && cp .sops.yaml flake.nix vars.nix ../fresh && cd ../fresh && ${secretsTool} sync --generated-only | grep -c 'nothing generated' >/dev/null && [ ! -e secrets ]";
      }
    ];
  };

  # The template's workflows: generate, commit, then render; never a loop.
  template-secrets-workflow = expect "template-secrets-workflow" [
    (is (
      stepIndex renderSteps (s: (s.id or null) == "generate")
      < stepIndex renderSteps (s: (s.id or null) == "build")
      &&
        stepIndex renderSteps (s: (s.id or null) == "generate")
        < stepIndex renderSteps (s: (s.name or "") == "Commit rendered manifests")
    ) "the render workflow generates the Secrets before it renders")
    (is (
      lib.hasInfix "nix run .#secrets -- sync --generated-only" generateStep.run
      && lib.hasInfix "git commit" generateStep.run
      && lib.hasInfix "chore(secrets): generate $names [skip ci]" generateStep.run
      && lib.hasInfix "git push -q origin HEAD:main" generateStep.run
      && lib.hasInfix "git diff --cached --quiet" generateStep.run
    ) "it commits them to main (once, only when something changed), marked [skip ci]")
    (is (
      lib.hasInfix "set +x" generateStep.run && lib.hasInfix "pipefail" generateStep.run
    ) "no tracing; a failed generation fails the step")
    (is (render.permissions.contents == "write") "the render workflow may push (contents: write)")
    (is (lib.all
      (
        n:
        lib.hasInfix "steps.generate.outputs.skip != 'true'" (
          (lib.findFirst (s: (s.name or "") == n) { } renderSteps)."if" or ""
        )
      )
      [
        "Build nixidy environment"
        "Commit rendered manifests"
      ]
    ) "when main moved on, the newer push's run renders (nothing rendered with values main never gets)")
    (is (
      let
        gen = stepIndex ciSteps (s: lib.hasInfix "sync --generated-only" (s.run or ""));
      in
      gen < stepIndex ciSteps (s: (s.name or "") == "nix flake check")
      && !(lib.hasInfix "git push" (lib.elemAt ciSteps gen).run)
      && ci.permissions.contents == "read"
    ) "CI generates them for its check only, before it, and never commits")
  ];
}
