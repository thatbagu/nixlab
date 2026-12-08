# Pi-hole on Kubernetes is Ready only once its API answers that DNS is up.
# The chart's own readiness check (curl --silent ... | jq ...) passed when
# nothing answered (a pipe's status is jq's, and jq takes empty input), so
# on a fresh volume, while Pi-hole built its blocklist before starting its
# web server, it looked Ready and ExternalDNS (the next sync wave)
# crash-looped on connection refused.
{
  expect,
  is,
  labs,
  lib,
  object,
  pkgs,
}:

let
  pihole =
    lib.findFirst (c: c.name == "pihole") null
      (object labs.default "pihole" "Deployment" "pihole").spec.template.spec.containers;
  inherit (pihole.readinessProbe.exec) command;
  script = lib.last command;
in
{
  # The rendered probe: a shell command whose curl fails on an error
  # status and whose jq fails on no input. Liveness keeps the chart's
  # lenient check (a strict one would restart Pi-hole during its first
  # blocklist build).
  pihole-readiness = expect "pihole-readiness" [
    (is (
      lib.take 2 command == [
        "/bin/sh"
        "-c"
      ]
    ) "the readiness probe is a shell command: ${builtins.toJSON command}")
    (is (lib.hasInfix "curl -fsS " script) "its curl fails on an error status: ${script}")
    (is (lib.hasInfix "jq -e " script) "its jq fails on no input: ${script}")
    (is (
      pihole ? livenessProbe && !(pihole ? startupProbe)
    ) "liveness is still the chart's, and no startup probe was added")
  ];

  # The rendered probe run against a stand-in curl: no answer (connection
  # refused), an empty answer, an error status, DNS not up yet: not
  # Ready; DNS up: Ready. (dash, as strict as the image's busybox sh.)
  pihole-readiness-probe =
    let
      fakeCurl = pkgs.writeShellScriptBin "curl" ''
        fail=
        for a in "$@"; do case "$a" in -f*) fail=1 ;; esac; done
        case "$ANSWER" in
          refused) exit 7 ;;
          empty) exit 0 ;;
          error) [ -n "$fail" ] && exit 22; echo '{"error":{"key":"bad_request"}}' ;;
          *) echo "$ANSWER" ;;
        esac
      '';
    in
    pkgs.runCommand "pihole-readiness-probe"
      {
        nativeBuildInputs = [
          fakeCurl
          pkgs.jq
          pkgs.dash
        ];
        inherit script;
      }
      ''
        probe() { ANSWER=$1 dash -c "$script" >/dev/null 2>&1; }
        for a in refused empty error '{"dns":false,"https_port":0}' '{"https_port":0}'; do
          if probe "$a"; then echo "Ready on: $a"; exit 1; fi
        done
        probe '{"dns":true,"https_port":0}' || { echo "not Ready on an answer with DNS up"; exit 1; }
        touch $out
      '';
}
