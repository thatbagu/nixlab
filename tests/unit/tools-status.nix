# What the commands report about a lab: nixlab status, routes, logs and ca.
{
  baseVars,
  is,
  labs,
  lib,
  master,
  mkTestLab,
  mkTools,
  pkgs,
  testLib,
  tools,
  variants,
}:

testLib.withFishLogin [ "tool-status" "tool-logs" "tool-ca" ] {
  # nix run .#status with nodes (the test vars): a node with continuous
  # deploys shows its last deployed commit, one without shows nothing more.
  tool-status =
    let
      inherit ((mkTools { vars = baseVars; })) status;
      # The master's kubectl: backup CronJobs, and (with FAIL_PODS set) a
      # query that fails.
      kubectl = pkgs.writeShellScriptBin "kubectl" ''
        case "$*" in
          "get crd"*) ;;
          "get cronjobs"*)
            echo "longhorn-system backup-daily 2026-11-29T03:00:12Z 0 3 * * *"
            echo "longhorn-system backup-offsite-copy <none> 0 5 * * *"
            echo "myapp myapp-db-dump 2026-11-29T02:00:05Z 0 2 * * *"
            echo "dns ddns 2026-11-29T03:05:00Z */5 * * * *"
            ;;
          "get pods"*)
            if [ -n "''${FAIL_PODS:-}" ]; then echo "The connection to the server was refused" >&2; exit 1; fi
            echo "myapp myapp-x 1/1 Running 0 1d"
            ;;
        esac
      '';
      ssh = pkgs.writeShellScriptBin "fake-ssh" ''
        cmd="$(${testLib.sshCommand} "''${@: -1}")"; host="''${@: -2:1}"
        case "$cmd" in
          *nixos-upgrade*)
            printf 'success Thu 2026-11-26 03:30:00 UTC\n0\n'
            printf 'system-42-link /nix/store/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa-nixos-system-x-26.05 26.05.20261120.abcdef (Yarara)\n'
            if [[ "$host" == *tmaster* ]]; then printf 'abcdef1234567890 done\n'; fi
            # Connections isolation refused in the last hour (ulogd's log).
            if [[ "$cmd" == *ulogd* ]]; then
              if [[ "$host" == *tmaster* ]]; then echo "blocked 0"; else echo "blocked 3"; fi
              # (grep -c's exit status when it counts none: the command
              # still succeeds, the node isn't taken as unreachable.)
              [[ "$cmd" == *"grep -vc"*"|| true" ]] || exit 1
            fi
            ;;
          'bash -s') PATH=${kubectl}/bin:$PATH ${pkgs.bash}/bin/bash -s; exit $? ;;
        esac
        exit 0
      '';
    in
    testLib.mkSandboxTest {
      name = "status";
      runtimeInputs = [
        status
      ];
      setup = "mkdir repo && cd repo && touch flake.nix vars.nix && export NIXLAB_SSH=${ssh}/bin/fake-ssh";
      steps = [
        {
          desc = "a node with continuous deploys: its last commit and the result";
          succeed = "nixlab-status > out.txt 2>&1; grep -cE '^ +deployed abcdef1 [(]done[)]$' out.txt >/dev/null";
        }
        {
          desc = "only for that node";
          succeed = "[ \"$(grep -c deployed out.txt)\" = 1 ]";
        }
        {
          desc = "each node's NixOS generation";
          succeed = "grep -cE '^ +NixOS 26.05.20261120.abcdef [(]Yarara[)], generation 42, running aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa-nixos-system-x-26.05$' out.txt >/dev/null";
        }
        {
          desc = "a node whose apps' isolation refused connections in the last hour says how many, and where to see them";
          succeed = "[ \"$(grep -c 'isolation refused 3 connection(s) in the last hour: journalctl -t ulogd on it shows them' out.txt)\" = 1 ] && ! grep -q 'isolation refused 0' out.txt";
        }
        {
          desc = "its count isn't taken for a deployed commit (a node without continuous deploys)";
          succeed = "! grep -q 'deployed blocked' out.txt";
        }
        {
          desc = "the backup CronJobs' last success: Longhorn's, the off-site copy, the dumps (not other CronJobs)";
          succeed = "grep -cE '^longhorn-system +backup-daily +2026-11-29T03:00:12Z' out.txt >/dev/null && grep -cE 'backup-offsite-copy +<none>' out.txt >/dev/null && grep -cE '^myapp +myapp-db-dump ' out.txt >/dev/null && ! grep -q ddns out.txt";
        }
        {
          desc = "a kubectl query that fails is an error and the exit status, not \"none\"";
          succeed = "! FAIL_PODS=1 nixlab-status > fail.txt 2>&1 && grep -c 'ERROR: kubectl get pods -A --no-headers: The connection to the server was refused' fail.txt >/dev/null && ! sed -n '/Pods not running/,$p' fail.txt | grep -qx none";
        }
        {
          desc = "and a working one isn't";
          succeed = "nixlab-status >/dev/null 2>&1";
        }
      ];
    };

  # With Cilium and monitoring: the connections isolation refused, from each
  # node's Cilium agent's metrics (its count since it started).
  tool-status-cilium =
    let
      inherit
        (mkTools {
          vars = lib.recursiveUpdate baseVars (
            lib.recursiveUpdate variants.cilium.overrides { monitoring.enable = true; }
          );
        })
        status
        ;
      ssh = pkgs.writeShellScriptBin "fake-ssh" ''
        cmd="$(${testLib.sshCommand} "''${@: -1}")"; host="''${@: -2:1}"
        case "$cmd" in
          *nixos-upgrade*)
            printf 'success Thu 2026-11-26 03:30:00 UTC\n0\n'
            printf 'system-42-link /nix/store/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa-nixos-system-x-26.05 26.05.20261120.abcdef (Yarara)\n'
            if [[ "$cmd" == *"127.0.0.1:9962/metrics"*"|| true" && "$cmd" != *ulogd* ]]; then
              # tmaster's address is overridden (variants.cilium.overrides);
              # tworker keeps its default (<hostname>.local).
              if [[ "$host" == *192.168.1.10 ]]; then echo "blocked 0"; else echo "blocked 7"; fi
            fi
            ;;
        esac
        exit 0
      '';
    in
    testLib.mkSandboxTest {
      name = "status-cilium";
      runtimeInputs = [ status ];
      setup = "mkdir repo && cd repo && touch flake.nix vars.nix && export NIXLAB_SSH=${ssh}/bin/fake-ssh";
      steps = [
        {
          desc = "a node whose Cilium agent counted refused connections says how many, and where to see them";
          succeed = "nixlab-status > out.txt 2>&1; [ \"$(grep -c 'isolation refused 7 connection(s) since Cilium started on it: kubectl -n kube-system exec <its cilium pod> -- hubble observe --verdict DROPPED shows them' out.txt)\" = 1 ] && ! grep -q 'isolation refused 0' out.txt";
        }
      ];
    };

  # nixlab status lists the catalog's apps and where each runs (before any
  # SSH: here it fails, on purpose).
  tool-status-catalog = testLib.mkSandboxTest {
    name = "status-catalog";
    runtimeInputs = [
      (mkTools { vars = lib.recursiveUpdate baseVars variants.catalog-k8s.overrides; }).status
    ];
    setup = "mkdir repo && cd repo && touch flake.nix vars.nix";
    steps = [
      {
        desc = "each catalog app, how it runs (on Kubernetes: chart, image or NixOS image), where, and who reaches it";
        succeed = "NIXLAB_SSH=false nixlab-status > out 2>&1 || true; grep -qE '^jellyfin +kubernetes \\(image\\) ' out && grep -qE '^nextcloud +kubernetes \\(NixOS image\\) ' out && grep -qE '^vaultwarden +kubernetes \\(image\\) ' out && grep -qE '^uptime-kuma +native on tmaster ' out && grep -qE 'vaultwarden.yourdomain.example.com +vpn' out && grep -qE 'jellyfin.yourdomain.example.com +lan' out";
      }
      {
        desc = "with the lab's catalog (mkFlake passes mkNixlab's catalogApps), the same";
        succeed = "NIXLAB_SSH=false ${
          (mkTools {
            vars = lib.recursiveUpdate baseVars variants.catalog-k8s.overrides;
            inherit (labs.catalog-k8s) catalogApps;
          }).status
        }/bin/nixlab-status > lab 2>&1 || true; cmp out lab";
      }
    ];
  };

  # nixlab status, against a master that's this sandbox (a stand-in ssh and
  # kubectl): a NixOS image its node doesn't have yet is named, with what
  # to do; one that's running isn't.
  tool-status-nixos-image =
    let
      ssh = pkgs.writeShellScriptBin "ssh" ''exec bash -c "''${*: -1}"'';
      kubectl = pkgs.writeShellScriptBin "kubectl" ''
        case "$*" in
          *nixlab.dev/kind=nixos-image*)
            echo "nextcloud   nextcloud-5d8f   ErrImageNeverPull   docker.io/nixlab-catalog/nextcloud:0123456789abcdef"
            echo "jellyfin    jellyfin-7c9a    <none>              docker.io/nixlab-catalog/jellyfin:fedcba9876543210"
            ;;
        esac
      '';
    in
    testLib.mkSandboxTest {
      name = "status-nixos-image";
      runtimeInputs = [
        (mkTools { vars = lib.recursiveUpdate baseVars variants.catalog-k8s.overrides; }).status
        kubectl
        pkgs.gawk
      ];
      setup = "mkdir repo && cd repo && touch flake.nix vars.nix";
      steps = [
        {
          desc = "a NixOS image not on its node yet, by app and tag, with what to do";
          succeed = "NIXLAB_SSH=${ssh}/bin/ssh nixlab-status > out 2>&1 || true; cat out; grep -qF 'catalog image nextcloud:0123456789abcdef (nextcloud/nextcloud-5d8f) is not on its node yet: its node switches by itself within minutes (nixlab upgrade does it at once)' out";
        }
        {
          desc = "with autoUpgrade.imageSwitch = false: switch the nodes yourself";
          succeed = "NIXLAB_SSH=${ssh}/bin/ssh ${
            (mkTools {
              vars = lib.recursiveUpdate (lib.recursiveUpdate baseVars variants.catalog-k8s.overrides) {
                autoUpgrade.imageSwitch = false;
              };
            }).status
          }/bin/nixlab-status > out2 2>&1 || true; grep -qF 'is not on its node yet: run nixlab upgrade (or wait for the nightly upgrade)' out2";
        }
        {
          desc = "a running one isn't listed";
          fail = "grep -q 'catalog image jellyfin' out";
        }
      ];
    };

  # nix run .#routes, on the native-apps lab's render (a native app, a
  # NixOS-module one, and one on Kubernetes).
  tool-routes =
    let
      dataOf =
        lab:
        pkgs.writeText "apps.json" (
          builtins.toJSON (
            import ../../lib/build/apps-data.nix {
              inherit lib;
              inherit (lab.nixidyEnv) config;
              # As mkFlake hands it: catalog-k8s's apps get their handover.
              catalog = lab.catalogApps;
            }
          )
        );
      data = dataOf labs.native-apps;
      # Catalog apps as NixOS images.
      images = dataOf labs.catalog-k8s;
      apps =
        { nixlab, charts, ... }:
        lib.mkMerge [
          (nixlab.app {
            name = "nat";
            port = 8081;
            image = "x";
            volumes.data = {
              size = "1Gi";
              native = "/data";
            };
            runtime = "native";
            node = "tmaster";
          })
          (nixlab.webApp {
            name = "vol";
            image = "x";
            port = 80;
            storage."/data" = "1Gi";
          })
          # Not isolated.
          (nixlab.webApp {
            name = "opn";
            image = "x";
            port = 80;
            isolation = false;
          })
          # VPN-only: no HTTPRoute, still listed.
          (nixlab.webApp {
            name = "vlt";
            image = "x";
            port = 80;
            exposure = "vpn";
          })
          # A chart's StatefulSet: its volume comes from a claim template.
          (nixlab.chartApp {
            name = "sts";
            chart = charts.metallb.metallb;
            host = "sts.yourdomain.example.com";
            backupClaims = [ "data-sts-0" ];
            extraResources = [
              {
                apiVersion = "apps/v1";
                kind = "StatefulSet";
                metadata = {
                  name = "sts";
                  namespace = "sts";
                };
                spec.volumeClaimTemplates = [ { metadata.name = "data"; } ];
              }
            ];
          })
        ];
      # Per-app backups off: nothing is backed up, whatever the app.
      off = dataOf (mkTestLab {
        overrides.nodes.tmaster.address = "192.168.1.10";
        extraAppModules = [ apps ];
      });
      on = dataOf (mkTestLab {
        overrides = {
          nodes.tmaster.address = "192.168.1.10";
          backups = {
            target = "s3://homelab-backup@auto/longhorn";
            s3Endpoint = "https://r2.example.com";
            apps.enable = true;
          };
        };
        extraAppModules = [ apps ];
      });
    in
    testLib.mkSandboxTest {
      name = "routes";
      runtimeInputs = [
        tools.routes
        pkgs.jq
      ];
      setup = "mkdir repo && cd repo && touch flake.nix vars.nix && export NIXLAB_APPS_DATA=${data}";
      steps = [
        {
          desc = "a native app: its host, the node it runs on, its data backed up";
          succeed = "nixlab-routes | grep -E '^whoami.yourdomain.example.com +lan +whoami +node tmaster +1 volume[(]s[)], backed up' >/dev/null";
        }
        {
          desc = "an app on Kubernetes";
          succeed = "nixlab-routes | grep -E '^k8sapp.yourdomain.example.com +lan +k8sapp +kubernetes +-' >/dev/null";
        }
        {
          desc = "a catalog app's NixOS image says so";
          succeed = "NIXLAB_APPS_DATA=${images} nixlab-routes | grep -E '^nextcloud.yourdomain.example.com +lan +nextcloud +kubernetes [(]NixOS image[)] +3 volume' >/dev/null";
        }
        {
          desc = "a VPN-only app (no route through the gateway) shows, as vpn";
          succeed = "NIXLAB_APPS_DATA=${off} nixlab-routes | grep -E '^vlt.yourdomain.example.com +vpn +vlt +kubernetes +-' >/dev/null";
        }
        {
          desc = "each app namespace's isolation and who gets in: the gateway, the VPN, automatic allows (a chart's webhook)";
          succeed = "NIXLAB_APPS_DATA=${off} nixlab-routes > out; cat out; grep -E '^vol +vol +on +its own pods; gateway$' out && grep -E '^vlt +vlt +on +its own pods; VPN$' out && grep -E '^sts +sts +on +its own pods; gateway; .*the nodes on metallb-webhook-service:9443 [(]webhook[)]' out";
        }
        {
          desc = "an app with isolation = false: off, everyone gets in";
          succeed = "NIXLAB_APPS_DATA=${off} nixlab-routes | grep -E '^opn +opn +off +everyone [(]isolation = false[)]$' >/dev/null";
        }
        {
          desc = "without isolation (networkPolicies.enable = false): no isolation table";
          succeed = "jq 'del(.isolation)' ${off} > noiso.json; NIXLAB_APPS_DATA=noiso.json nixlab-routes > out; ! grep -q '^NAMESPACE' out && grep -q '^vol' out";
        }
        {
          desc = "--json for scripts";
          succeed = "[ \"$(nixlab-routes --json | jq -r '.[] | select(.app == \"kuma\") | .node')\" = tmaster ]";
        }
        {
          desc = "per-app backups off: native and Kubernetes volumes show as not backed up";
          succeed = "NIXLAB_APPS_DATA=${off} nixlab-routes > out; grep -E '^nat[.].* NOT backed up' out && grep -E '^vol[.].* NOT backed up' out && ! grep -E ', backed up' out";
        }
        {
          desc = "a chart's StatefulSet volume (backupClaims) counts, and is backed up with backups on";
          succeed = "NIXLAB_APPS_DATA=${on} nixlab-routes > out; grep -E '^sts[.].* 1 volume[(]s[)], backed up' out && grep -E '^vol[.].* 1 volume[(]s[)], backed up' out";
        }
      ];
    };

  # nixlab logs: an app's logs wherever it runs, or a node's, from the
  # render. The fake ssh runs the remote command here, with stand-ins for
  # the node's commands that print how they were called.
  tool-logs =
    let
      dataOf =
        lab:
        pkgs.writeText "apps.json" (
          builtins.toJSON (
            import ../../lib/build/apps-data.nix {
              inherit lib pkgs;
              inherit (lab.nixidyEnv) config;
              # As mkFlake hands it (these labs have no catalog apps on
              # Kubernetes: no nativeDirs to evaluate; logs reads neither).
              catalog = lab.catalogApps;
            }
          )
        );
      # A Podman app (whoami), a NixOS-module one (kuma, as the unit
      # uptime-kuma.service, with DynamicUser) and one on Kubernetes.
      native = dataOf labs.native-apps;
      # A webApp with a sidecar and an init container, and a chart's
      # StatefulSet whose app container isn't the first.
      k8s = dataOf (mkTestLab {
        extraAppModules = [
          (
            { nixlab, charts, ... }:
            lib.mkMerge [
              (nixlab.webApp {
                name = "web";
                image = "x";
                port = 80;
                sidecars = [
                  {
                    name = "proxy";
                    image = "y";
                  }
                ];
                initContainers = [
                  {
                    name = "setup";
                    image = "z";
                  }
                ];
              })
              (nixlab.chartApp {
                name = "db";
                chart = charts.metallb.metallb;
                extraResources = [
                  {
                    apiVersion = "apps/v1";
                    kind = "StatefulSet";
                    metadata = {
                      name = "db";
                      namespace = "db";
                    };
                    spec.template.spec.containers = [
                      {
                        name = "metrics";
                        image = "m";
                      }
                      {
                        name = "db";
                        image = "d";
                      }
                    ];
                  }
                ];
              })
            ]
          )
        ];
      });
      node = pkgs.runCommand "fake-node" { } ''
        mkdir -p $out/bin
        for c in kubectl journalctl; do
          printf '#!${pkgs.runtimeShell}\necho "%s $*"\n' "$c" > $out/bin/$c
        done
        printf '#!${pkgs.runtimeShell}\nexec "$@"\n' > $out/bin/sudo
        chmod +x $out/bin/*
      '';
      ssh = pkgs.writeShellScriptBin "fake-ssh" ''
        echo "$*" >> "$HOME/ssh.log"
        for a; do last=$a; done
        [ -z "''${NO_SSH:-}" ] || exit 255
        [ "$last" != true ] || exit 0
        exec env -i HOME="$HOME" PATH="${node}/bin:$PATH" ${pkgs.bash}/bin/bash -c "$last"
      '';
      inherit
        (
          (mkTools {
            vars = lib.recursiveUpdate baseVars { nodes.tmaster.address = "192.168.1.10"; };
          })
        )
        logs
        ;
    in
    testLib.mkSandboxTest {
      name = "logs";
      runtimeInputs = [ logs ];
      setup = "mkdir repo && cd repo && touch flake.nix vars.nix && export NIXLAB_APPS_DATA=${native} NIXLAB_SSH=${ssh}/bin/fake-ssh";
      steps = [
        {
          desc = "an app on Kubernetes: all its containers, from a master over SSH (--dry-run says so)";
          succeed = "nixlab-logs --dry-run k8sapp > out && grep -F 'over SSH as ci@192.168.1.10:' out && grep -F 'export KUBECONFIG=/etc/rancher/k3s/k3s.yaml; exec kubectl -n k8sapp logs deploy/k8sapp --all-containers --prefix' out && grep -F -- '--tail 200' out";
        }
        {
          desc = "a webApp with a sidecar and an init container: every container, its Deployment";
          succeed = "NIXLAB_APPS_DATA=${k8s} nixlab-logs web | grep -F 'kubectl -n web logs deploy/web --all-containers --prefix'";
        }
        {
          desc = "a StatefulSet; one container by name";
          succeed = "NIXLAB_APPS_DATA=${k8s} nixlab-logs db | grep -F 'kubectl -n db logs sts/db' && NIXLAB_APPS_DATA=${k8s} nixlab-logs web proxy | grep -F 'logs deploy/web -c proxy --prefix'";
        }
        {
          desc = "-f follows, --since starts there";
          succeed = "nixlab-logs -f --since 1h k8sapp | grep -F -- '--prefix --max-log-requests 20 -f --tail 50 --since 1h'";
        }
        {
          desc = "a native Podman app: its unit's journal on its node";
          succeed = "nixlab-logs whoami | grep -F 'journalctl --no-pager -n 200 -u podman-whoami.service'";
        }
        {
          desc = "a native NixOS-module app: its service's journal (DynamicUser's unit name)";
          succeed = "nixlab-logs kuma | grep -F 'journalctl --no-pager -n 200 -u uptime-kuma.service'";
        }
        {
          desc = "a node: its errors since boot, or one unit (by hostname or its name in vars.nix)";
          succeed = "nixlab-logs tmaster | grep -F 'journalctl --no-pager -n 200 -b -p err' && nixlab-logs tmaster nixos-upgrade | grep -F 'journalctl --no-pager -n 200 -u nixos-upgrade'";
        }
        {
          desc = "an unknown name lists the apps and nodes";
          succeed = "if nixlab-logs nope 2>err; then exit 1; fi; grep -F 'No app or node named \"nope\"' err && grep -x '  kuma' err && grep -F 'Its nodes:' err";
        }
        {
          desc = "no master answering is said so";
          succeed = "if NO_SSH=1 nixlab-logs k8sapp 2>err; then exit 1; fi; grep -F 'No master answered over SSH (192.168.1.10)' err";
        }
      ];
    };

  # nixlab ca: the internal CA's public certificate, over SSH from a master
  # (a fake ssh running the remote command here, with a stand-in kubectl
  # that answers only for homelab-ca's ca.crt, and logs what it was asked).
  tool-ca =
    let
      cert = pkgs.runCommand "test-ca.crt" { nativeBuildInputs = [ pkgs.openssl ]; } ''
        openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes \
          -keyout key.pem -subj /CN=test-ca -days 1 -out $out 2>/dev/null
      '';
      key = pkgs.runCommand "test-key.pem" { nativeBuildInputs = [ pkgs.openssl ]; } ''
        openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:prime256v1 -out $out
      '';
      kubectl = pkgs.writeShellScriptBin "kubectl" ''
        echo "$*" >> "$KUBECTL_LOG"
        [ "$*" = "-n dns-system get secret homelab-ca -o jsonpath={.data.ca\.crt}" ] || exit 1
        if [ -n "''${WITH_KEY:-}" ]; then cat ${cert} ${key} | base64 -w0; else base64 -w0 < ${cert}; fi
      '';
      ssh = pkgs.writeShellScriptBin "fake-ssh" ''
        [ -z "''${NO_SSH:-}" ] || exit 255
        PATH=${kubectl}/bin:$PATH exec ${pkgs.bash}/bin/bash -c "''${*: -1}"
      '';
      toolsFor = overrides: mkTools { vars = lib.recursiveUpdate baseVars overrides; };
      internal = (toolsFor { cloudflare.enable = false; }).ca;
      letsencrypt = (toolsFor { }).ca;
    in
    testLib.mkSandboxTest {
      name = "ca";
      runtimeInputs = [
        internal
        pkgs.openssl
      ];
      setup = "mkdir -p repo/sub && cd repo && touch flake.nix vars.nix && export NIXLAB_SSH=${ssh}/bin/fake-ssh KUBECTL_LOG=$PWD/kubectl.log";
      steps = [
        {
          desc = "prints the CA's certificate, its SHA-256 fingerprint on stderr";
          succeed = "nixlab-ca > out 2> err && cmp out ${cert} && grep -F \"SHA-256 fingerprint: $(openssl x509 -in ${cert} -noout -fingerprint -sha256 | cut -d= -f2)\" err && grep -F 'https://ca.yourdomain.example.com' err";
        }
        {
          desc = "asks for homelab-ca's ca.crt only, never its key";
          succeed = "grep -F 'get secret homelab-ca -o jsonpath={.data.ca\\.crt}' kubectl.log && ! grep -q 'tls.key' kubectl.log";
        }
        {
          desc = "--out saves it where you ran it";
          succeed = "(cd sub && nixlab-ca --out my.crt 2> ../err) && cmp sub/my.crt ${cert} && grep -F \"Saved the CA's certificate to $PWD/sub/my.crt.\" err";
        }
        {
          desc = "an answer with a private key in it is refused, and not printed";
          succeed = "if WITH_KEY=1 nixlab-ca > out 2> err; then exit 1; fi; [ ! -s out ] && grep -F \"Couldn't read the CA's certificate\" err";
        }
        {
          desc = "no master answering is said so";
          succeed = "if NO_SSH=1 nixlab-ca 2> err; then exit 1; fi; grep -F 'No master answered over SSH' err";
        }
        {
          desc = "an unknown argument is a usage error";
          succeed = "set +e; nixlab-ca --nope 2> err; s=$?; [ $s = 2 ] && grep -F 'usage: nixlab ca [--out <file>]' err";
        }
        {
          desc = "with Let's Encrypt (Cloudflare) there's no CA to fetch: it says so, without SSH";
          succeed = "NIXLAB_SSH=false ${letsencrypt}/bin/nixlab-ca > out 2> err && [ ! -s out ] && grep -F \"Let's Encrypt\" err";
        }
      ];
    };
}
