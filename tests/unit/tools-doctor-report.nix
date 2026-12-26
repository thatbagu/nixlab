# nixlab doctor --report (tools/ops/doctor.nix, tools/ops/doctor-report.sh):
# a support bundle for a bug report. A fake ssh stands in for the nodes (one
# answers with a failing systemd unit and a crash-looping pod's log, one
# doesn't); the leak guard (template/.githooks/pre-commit) must never let a
# secret through, redacted or not.
{
  baseVars,
  mkTools,
  pkgs,
  testLib,
}:

let
  inherit (mkTools { vars = baseVars; }) doctor;
  # true: reachable. The native per-node script (doctor-report.sh): a
  # canned failing unit. The Kubernetes pods script: a canned crash-looping
  # pod. Everything else (nixlab-status' own queries, among them): nothing
  # answers, which is fine -- it isn't what these tests are about.
  ssh = pkgs.writeShellScriptBin "fake-ssh" ''
        cmd="$(${testLib.sshCommand} "''${@: -1}")"
        host="''${@: -2:1}"
        case "$host" in
          *tworker*) exit 255 ;;
        esac
        case "$cmd" in
          true) exit 0 ;;
          *systemd-detect-virt*)
            cat <<'OUT'
    ARCH x86_64
    VIRT kvm
    NIXOS 26.05.20261201.abcdef (Yarara)
    UNIT k3s.service
    Dec 01 00:00:00 tmaster k3s[1]: FATAL: test failure line
    connecting to https://admin:SuperSecretPass1@db.example.test/path
    password=hunterFakePw2
    secret: "s3kr3tFakeValue"
    Authorization: Bearer fakeBearerTokenValue123456
    X-Api-Key: fakeApiKeyHeaderValue98765
    AKIAIOSFODNN7EXAMPLE
    ghp_xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx
    eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiIxMjM0NTY3ODkwIiwibmFtZSI6IkpvaG4gRG9lIiwiaWF0IjoxNTE2MjM5MDIyfQ.SflKxwRJSMeKKF2QT4fwpMeJf36POk6yJV_adQssw5c
    sops: ENC[AES256_GCM,data:abcd1234==,iv:ef567890==,tag:1234abcd==,type:str]
    UNIT-END
    OUT
            ;;
          *"kubectl get pods -A"*)
            cat <<'OUT'
    POD myapp/myapp-x
    Error: test crash log line
    POD-END
    OUT
            ;;
          *) exit 1 ;;
        esac
  '';
in
{
  tool-doctor-report = testLib.mkSandboxTest {
    name = "doctor-report";
    runtimeInputs = [ doctor ];
    setup = ''
            mkdir repo && cd repo
            touch flake.nix
            cat > vars.nix <<'VARS'
            {
              username = "ci";
              domain = "example.test";
              clusterSshKey = "ssh-ed25519 AAAAFAKEPUBLICKEY ci@test";
              myApiToken = "sk_live_FAKETOKENVALUE123456";
              normalSetting = "keep-me-visible";
            }
      VARS
            export NIXLAB_SSH=${ssh}/bin/fake-ssh
    '';
    steps = [
      {
        desc = "prints a paste-able bundle, exit 0";
        succeed = "nixlab-doctor --report > out.txt";
      }
      {
        desc = "its version and sections";
        succeed = ''
          grep -c '^# nixlab support bundle' out.txt >/dev/null
          grep -c '^## Version' out.txt >/dev/null
          grep -c '^## vars.nix' out.txt >/dev/null
          grep -c '^## nixlab status' out.txt >/dev/null
          grep -c '^## nixlab doctor' out.txt >/dev/null
          grep -c '^## Nodes' out.txt >/dev/null
          grep -c -- '- nixlab: ? (?)' out.txt >/dev/null
          grep -c -- '- platform: Kubernetes' out.txt >/dev/null
        '';
      }
      {
        desc = "vars.nix: every secret-ish value redacted, a plain one kept";
        succeed = ''
          grep -c 'clusterSshKey = <redacted>;' out.txt >/dev/null
          grep -c 'myApiToken = <redacted>;' out.txt >/dev/null
          grep -c 'normalSetting = "keep-me-visible";' out.txt >/dev/null
          ! grep -q AAAAFAKEPUBLICKEY out.txt
          ! grep -q sk_live_FAKETOKENVALUE123456 out.txt
        '';
      }
      {
        desc = "the node that answered: its platform, and its failing unit's log";
        succeed = ''
          grep -c '### tmaster (tmaster.local)' out.txt >/dev/null
          grep -c -- '- CPU: x86_64' out.txt >/dev/null
          grep -c -- '- virtualized: kvm' out.txt >/dev/null
          grep -c -- '- NixOS: 26.05.20261201.abcdef (Yarara)' out.txt >/dev/null
          grep -c '#### k3s.service' out.txt >/dev/null
          grep -c 'FATAL: test failure line' out.txt >/dev/null
        '';
      }
      {
        desc = "an app's own log: every credential shape redacted, none of them survive";
        succeed = ''
          ! grep -q SuperSecretPass1 out.txt
          ! grep -q hunterFakePw2 out.txt
          ! grep -q s3kr3tFakeValue out.txt
          ! grep -q fakeBearerTokenValue123456 out.txt
          ! grep -q fakeApiKeyHeaderValue98765 out.txt
          ! grep -q AKIAIOSFODNN7EXAMPLE out.txt
          ! grep -q ghp_xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx out.txt
          ! grep -q eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9 out.txt
        '';
      }
      {
        desc = "...but the line stays useful: the host, the field name, the header name";
        succeed = ''
          grep -c 'connecting to https://admin:<redacted>@db.example.test/path' out.txt >/dev/null
          grep -c '^password=<redacted>$' out.txt >/dev/null
          grep -c '^secret: "<redacted>"$' out.txt >/dev/null
          grep -c '^Authorization: Bearer <redacted>$' out.txt >/dev/null
          grep -c '^X-Api-Key: <redacted>$' out.txt >/dev/null
        '';
      }
      {
        desc = "a sops ENC[...] value is ciphertext, not a leak: shown as-is, and said so";
        succeed = ''
          grep -c 'sops: ENC\[AES256_GCM,data:abcd1234==,iv:ef567890==,tag:1234abcd==,type:str\]' out.txt >/dev/null
          grep -c 'already encrypted' out.txt >/dev/null
        '';
      }
      {
        desc = "the node that didn't answer: said so, not hidden";
        succeed = ''
          grep -c '### tworker (tworker.local)' out.txt >/dev/null
          grep -c 'not reachable over SSH' out.txt >/dev/null
          grep -c '^## Unreachable nodes' out.txt >/dev/null
          grep -c -- '- tworker' out.txt >/dev/null
        '';
      }
      {
        desc = "Kubernetes: the crash-looping pod's log, from the master that answered";
        succeed = ''
          grep -c '^## Kubernetes' out.txt >/dev/null
          grep -c '#### myapp/myapp-x' out.txt >/dev/null
          grep -c 'Error: test crash log line' out.txt >/dev/null
        '';
      }
      {
        desc = "--out saves it instead of printing it";
        succeed = ''
          nixlab-doctor --report --out saved.md > out2.txt 2>err2.txt
          [ ! -s out2.txt ]
          grep -c 'Saved the report to' err2.txt >/dev/null
          # Both runs are real, separate invocations: the "Generated ..."
          # line carries the wall-clock time of each, so it alone may
          # differ. Everything else must be byte-identical.
          diff <(sed '3d' out.txt) <(sed '3d' saved.md)
        '';
      }
    ];
  };

  # The leak guard (reused, not a second one) refuses to print the report
  # -- line numbers only, never the secret itself -- when vars.nix still
  # has one in plain text, whatever key it's under.
  tool-doctor-report-leak = testLib.mkSandboxTest {
    name = "doctor-report-leak";
    runtimeInputs = [ doctor ];
    setup = ''
      mkdir repo && cd repo
      touch flake.nix
      export NIXLAB_SSH=false
    '';
    steps = [
      {
        desc = "a private key in vars.nix: refused, with a line number, never its content";
        succeed = ''
          printf 'x = 1;\n-----BEGIN OPENSSH PRIVATE KEY-----\nabc\n' > vars.nix
          if nixlab-doctor --report >out.txt 2>err.txt; then exit 1; fi
          [ ! -s out.txt ]
          grep -c 'refusing to print the report' err.txt >/dev/null
          grep -cE '^  line [0-9]+: a private key in plain text$' err.txt >/dev/null
          ! grep -q 'BEGIN OPENSSH PRIVATE KEY' out.txt err.txt
        '';
      }
      {
        desc = "an age secret key in vars.nix: refused the same way";
        succeed = ''
          printf 'x = 1;\n' > vars.nix
          printf 'y = "AGE-SECRET-KEY-%sABC";\n' 1 >> vars.nix
          if nixlab-doctor --report >out.txt 2>err.txt; then exit 1; fi
          [ ! -s out.txt ]
          grep -cE '^  line [0-9]+: an age secret key$' err.txt >/dev/null
          ! grep -q AGE-SECRET-KEY out.txt err.txt
        '';
      }
    ];
  };
}
