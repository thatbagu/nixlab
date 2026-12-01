# The command line (nixlab and its commands) in the build sandbox; the bigger
# tests have their own files in tests/ (tools.nix, lifecycle.nix, ...).
{
  baseVars,
  expect,
  is,
  labs,
  lib,
  master,
  mkNixlab,
  mkTestLab,
  mkTools,
  pkgs,
  renamedNodes,
  templateSecretsData,
  templateVars,
  testLib,
  tools,
  variants,
}:

{
  # nixlab's own tools (library = true: update, ...) accept nixlab's own
  # tree as the repository's root (Renovate's fixup runs `nix run
  # .#update`; after system/ moved, they refused it).
  tool-library-root = testLib.mkSandboxTest {
    name = "library-root";
    runtimeInputs = [
      (mkTools {
        vars = import ../../template/vars.nix;
        mode = "library";
      }).update
      pkgs.gnugrep
    ];
    setup = "cp -r ${lib.cleanSource ../../.} repo && chmod -R u+w repo && cd repo";
    steps = [
      {
        desc = "update runs in nixlab's repository";
        succeed = "out=$(nixlab-update list 2>&1 || true); [ \"$(grep -c 'Run this from the root' <<<\"$out\")\" = 0 ]";
      }
    ];
  };

  # nixlab status lists the catalog's apps and where each runs (before any
  # SSH: here it fails, on purpose).
  tool-status-catalog = testLib.mkSandboxTest {
    name = "status-catalog";
    runtimeInputs = [
      (mkTools { vars = lib.recursiveUpdate baseVars variants.catalog-k8s.overrides; }).status
      pkgs.gnugrep
    ];
    setup = "mkdir repo && cd repo && touch flake.nix vars.nix";
    steps = [
      {
        desc = "each catalog app, how it runs (on Kubernetes: chart, image or NixOS image), where, and who reaches it";
        succeed = "NIXLAB_SSH=false nixlab-status > out 2>&1 || true; grep -qE '^jellyfin +kubernetes \\(NixOS image\\) ' out && grep -qE '^uptime-kuma +native on tmaster ' out && grep -qE 'vaultwarden.yourdomain.example.com +vpn' out && grep -qE 'jellyfin.yourdomain.example.com +lan' out";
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
        pkgs.gnugrep
        pkgs.gawk
      ];
      setup = "mkdir repo && cd repo && touch flake.nix vars.nix";
      steps = [
        {
          desc = "a NixOS image not on its node yet, by app and tag, with what to do";
          succeed = "NIXLAB_SSH=${ssh}/bin/ssh nixlab-status > out 2>&1 || true; cat out; grep -qF 'catalog image nextcloud:0123456789abcdef (nextcloud/nextcloud-5d8f) is not on its node yet: run nix run .#upgrade (or wait for the nightly upgrade)' out";
        }
        {
          desc = "a running one isn't listed";
          fail = "grep -q 'catalog image jellyfin' out";
        }
      ];
    };
  # nixlab upgrade without Kubernetes: no kubectl to ask whether a node is
  # Ready, so it waits for the node to be back over SSH, booted and done
  # upgrading (it waited 20 minutes for kubectl, then stopped).
  tool-upgrade-no-kubernetes = testLib.mkSandboxTest {
    name = "upgrade-no-kubernetes";
    runtimeInputs = [
      (mkTools { vars = lib.recursiveUpdate baseVars variants.no-kubernetes-multi.overrides; }).upgrade
      pkgs.gnugrep
    ];
    setup = ''
      mkdir repo && cd repo && touch flake.nix vars.nix
      # Answers the readiness probe (the first time: still booting) and
      # records every command.
      cat > fake-ssh <<'EOF'
      #!/bin/sh
      for a; do last=$a; done
      echo "$last" >> "$HOME/ssh.log"
      case $last in
        *is-system-running*)
          if [ -e "$HOME/booted" ]; then echo "inactive running"; else touch "$HOME/booted"; echo "inactive starting"; fi ;;
        *"-p Result"*) echo success ;;
      esac
      EOF
      chmod +x fake-ssh
    '';
    steps = [
      {
        desc = "upgrade waits for each node to be back over SSH, never asks kubectl";
        timeout = 120;
        succeed = "NIXLAB_SSH=$PWD/fake-ssh nixlab-upgrade > out 2>&1 && [ \"$(grep -c 'success - back' out)\" = 2 ] && ! grep -q kubectl $HOME/ssh.log && grep -q 'sudo systemctl start nixos-upgrade.service' $HOME/ssh.log";
      }
    ];
  };

  # nixlab pair against an address with no SSH: it says so at once, with
  # ssh's error, instead of "a wrong code" and a wait; it never touches
  # known_hosts (the installer's host key is new each boot).
  tool-pair-unreachable = testLib.mkSandboxTest {
    name = "pair-unreachable";
    runtimeInputs = [
      (mkTools { vars = baseVars; }).pair
      pkgs.openssh
      pkgs.gnugrep
      pkgs.coreutils
    ];
    setup = ''
      mkdir -p repo "$HOME/.ssh" && cd repo && touch flake.nix vars.nix
      ssh-keygen -q -t ed25519 -N "" -f "$HOME/.ssh/nixlab-cluster"
    '';
    steps = [
      {
        desc = "pair: no SSH at the address is said as it is, not as a wrong code";
        timeout = 30;
        succeed = "! NIXLAB_PAIRING_CODE=123456 timeout 25 nixlab-pair 127.0.0.1 </dev/null 2>err && grep -q \"Couldn't reach 127.0.0.1\" err && grep -q 'Connection refused' err && ! grep -q 'wrong code' err && ! test -e $HOME/.ssh/known_hosts";
      }
    ];
  };

  # The `nix run` helpers, for real, in the build sandbox (tests/tools.nix).
  tools = import ../tools.nix {
    inherit pkgs tools testLib;
    # The template's Secrets plus a database's (nixlab.database), whose
    # password `nixlab secrets set` guards.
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
            ];
          }).nixidyEnv.config.nixlab.secrets
          )
          declared
          values
          ;
      };
    };
    formatTools = lib.genAttrs [ "toml" "yaml" ] (
      format:
      mkTools {
        vars = templateVars;
        secretsData = templateSecretsData;
        paths.vars = "vars.${format}";
      }
    );
  };
  # nixlab start, with scripted answers and stand-in tools (tests/start.nix).
  start = import ../start.nix { inherit pkgs testLib; };
  # Finished pods: those a controller replaced go, Job pods stay.
  gc-failed-pods =
    let
      kubectl = pkgs.writeShellScriptBin "kubectl" ''
        case "$*" in
          *"get pods"*) cat <<'J'
        {"items": [
          {"metadata": {"namespace": "longhorn-system", "name": "csi-attacher-1", "ownerReferences": [{"kind": "ReplicaSet"}]}},
          {"metadata": {"namespace": "db", "name": "pg-0", "ownerReferences": [{"kind": "StatefulSet"}]}},
          {"metadata": {"namespace": "nextcloud", "name": "dump-1", "ownerReferences": [{"kind": "Job"}]}},
          {"metadata": {"namespace": "default", "name": "bare"}}
        ]}
        J
          ;;
          *delete*) echo "$*" >> deleted ;;
        esac
      '';
    in
    testLib.mkSandboxTest {
      name = "gc-failed-pods";
      runtimeInputs = [
        (import ../../modules/nixos/cluster/failed-pods.nix { inherit pkgs kubectl; })
        pkgs.gnugrep
      ];
      steps = [
        {
          desc = "it runs";
          succeed = "nixlab-gc-failed-pods >/dev/null";
        }
        {
          desc = "a ReplicaSet's failed pod is deleted";
          succeed = "grep -c 'longhorn-system delete pod csi-attacher-1' deleted >/dev/null";
        }
        {
          desc = "a StatefulSet's failed pod is deleted";
          succeed = "grep -c 'db delete pod pg-0' deleted >/dev/null";
        }
        {
          desc = "a Job's failed pod stays";
          fail = "grep -q dump-1 deleted";
        }
        {
          desc = "a pod without a controller stays";
          fail = "grep -q bare deleted";
        }
      ];
    };
  # The bootstrap's first Longhorn sync, its jq program run on the rendered
  # Application: the operation must carry the app's sync options (the
  # namespace gets created) and its retry (a failure isn't final).
  bootstrap-longhorn-sync =
    let
      inherit ((master labs.default).systemd.services.argocd-bootstrap) script;
      program = lib.head (lib.splitString "' \\" (lib.last (lib.splitString "jq -c '" script)));
    in
    testLib.mkSandboxTest {
      name = "bootstrap-longhorn-sync";
      runtimeInputs = with pkgs; [
        jq
        yq-go
      ];
      setup = ''
        yq -o json ${labs.default.nixidyEnv.environmentPackage}/apps/Application-longhorn.yaml > app.json
        jq -c ${lib.escapeShellArg program} app.json > op.json
      '';
      steps = [
        {
          desc = "it creates the namespace";
          succeed = "jq -e '.operation.sync.syncOptions | index(\"CreateNamespace=true\")' op.json";
        }
        {
          desc = "it retries without giving up";
          succeed = "jq -e '.operation.retry.limit == -1' op.json";
        }
        {
          desc = "it syncs the rendered branch";
          succeed = "jq -e '.operation.sync.revision == \"k8s-rendered\"' op.json";
        }
      ];
    };
  # add-node, upgrade, status, doctor (tests/lifecycle.nix).
  tool-lifecycle = import ../lifecycle.nix { inherit pkgs testLib tools; };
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
        cmd="''${@: -1}"; host="''${@: -2:1}"
        case "$cmd" in
          *nixos-upgrade*)
            printf 'success Thu 2026-11-26 03:30:00 UTC\n0\n'
            printf 'system-42-link /nix/store/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa-nixos-system-x-26.05 26.05.20261120.abcdef (Yarara)\n'
            if [[ "$host" == *tmaster* ]]; then printf 'abcdef1234567890 done\n'; fi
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
        pkgs.gnugrep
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
  # move-app with a catalog app (its runtime is in vars.nix, not apps/):
  # the data moves, to where its node keeps a DynamicUser service's state,
  # and it prints what to set.
  tool-move-app-catalog =
    let
      data = pkgs.writeText "apps.json" (
        builtins.toJSON {
          native = { };
          kubernetes.uptime-kuma = {
            namespace = "uptime-kuma";
            volumes = [
              {
                path = "/var/lib/uptime-kuma";
                claim = "uptime-kuma-var-lib-uptime-kuma";
              }
            ];
            nativeDirs."/var/lib/uptime-kuma" = "/var/lib/private/uptime-kuma";
          };
        }
      );
      recordingSsh = pkgs.writeShellScriptBin "fake-ssh" ''echo "$@" >> "$HOME/ssh.log"; cat >/dev/null'';
    in
    testLib.mkSandboxTest {
      name = "move-app-catalog";
      runtimeInputs = [
        (mkTools {
          vars = lib.recursiveUpdate templateVars {
            apps = {
              uptime-kuma = {
                enable = true;
                nixosImage = true;
              };
              # Entries with a Kubernetes side of their own (the tests'):
              # refused, until the declarative runtime switch.
              whoami.enable = true;
              chartdemo.enable = true;
            };
          };
          extraCatalog = ../catalog;
        }).move-app
        pkgs.gnugrep
      ];
      setup = "mkdir repo && cd repo && touch flake.nix vars.nix && export NIXLAB_APPS_DATA=${data} NIXLAB_SSH=${recordingSsh}/bin/fake-ssh";
      steps = [
        {
          desc = "a catalog app moves without an app file";
          succeed = "nixlab-move-app uptime-kuma native --node box > out.txt";
        }
        {
          desc = "its data goes where its node keeps it";
          succeed = "grep -cF 'd=/persist/var/lib/private/uptime-kuma;' $HOME/ssh.log >/dev/null";
        }
        {
          desc = "it says what to set in vars.nix";
          succeed = "grep -cF 'apps.uptime-kuma = { ...; runtime = \"native\"; node = \"box\"; };' out.txt >/dev/null";
        }
        {
          desc = "a catalog app with a Kubernetes side of its own (an image, a chart) is refused, before anything moves";
          succeed = "for a in whoami chartdemo; do ! nixlab-move-app $a native --node box 2>err.txt && grep -cF \"$a runs its own Kubernetes side; moving it between runtimes comes with the declarative runtime switch.\" err.txt >/dev/null || exit 1; done; ! grep -q whoami $HOME/ssh.log";
        }
        {
          desc = "an app that's neither in apps/ nor the catalog is refused";
          succeed = "! nixlab-move-app nope native --node box 2>err.txt && grep -c 'catalog app' err.txt >/dev/null";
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
            state."/data" = "1Gi";
            runtime = "native";
            node = "tmaster";
          })
          (nixlab.webApp {
            name = "vol";
            image = "x";
            port = 80;
            storage."/data" = "1Gi";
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
          succeed = "NIXLAB_APPS_DATA=${images} nixlab-routes | grep -E '^jellyfin.yourdomain.example.com +lan +jellyfin +kubernetes [(]NixOS image[)] +1 volume' >/dev/null";
        }
        {
          desc = "a VPN-only app (no route through the gateway) shows, as vpn";
          succeed = "NIXLAB_APPS_DATA=${off} nixlab-routes | grep -E '^vlt.yourdomain.example.com +vpn +vlt +kubernetes +-' >/dev/null";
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
  # nixlab exec: into an app wherever it runs, from the render. The fake ssh
  # runs the remote command here, with stand-ins for the node's commands
  # (kubectl exec, podman exec and nsenter run the command themselves): the
  # quoting, stdin, stdout and the exit status go through for real.
  tool-exec =
    let
      dataOf =
        lab:
        pkgs.writeText "apps.json" (
          builtins.toJSON (
            import ../../lib/build/apps-data.nix {
              inherit lib pkgs;
              inherit (lab.nixidyEnv) config;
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
      kubectl = pkgs.writeShellScriptBin "kubectl" ''
        echo "kubectl $*" >> "$HOME/kubectl.log"
        case "$*" in
          *" get "*) if [ -n "''${NO_PODS:-}" ]; then echo 0; else echo 1; fi ;;
          *" exec "*) while [ "$1" != -- ]; do shift; done; shift; exec "$@" ;;
        esac
      '';
      node = pkgs.runCommand "fake-node" { } ''
        mkdir -p $out/bin
        cat > $out/bin/sudo <<'EOF'
        #!${pkgs.runtimeShell}
        exec "$@"
        EOF
        cat > $out/bin/podman <<'EOF'
        #!${pkgs.runtimeShell}
        echo "podman $*" >> "$HOME/podman.log"
        case "$1" in
          inspect) echo true ;;
          exec) shift; while [ "''${1#-}" != "$1" ]; do shift; done; shift; exec "$@" ;;
        esac
        EOF
        # The service's main process: the shell running the script (its
        # environment is readable here).
        cat > $out/bin/systemctl <<'EOF'
        #!${pkgs.runtimeShell}
        echo "systemctl $*" >> "$HOME/systemctl.log"
        case "$*" in
          *LoadState*) if [ -n "''${NO_UNIT:-}" ]; then echo not-found; else echo loaded; fi ;;
          *) if [ -n "''${STOPPED:-}" ]; then echo 0; else echo $PPID; fi ;;
        esac
        EOF
        cat > $out/bin/nsenter <<'EOF'
        #!${pkgs.runtimeShell}
        echo "nsenter $*" >> "$HOME/nsenter.log"
        while [ "$1" != /run/current-system/sw/bin/env ]; do shift; done; shift
        exec ${pkgs.coreutils}/bin/env "$@"
        EOF
        chmod +x $out/bin/*
      '';
      ssh = pkgs.writeShellScriptBin "fake-ssh" ''
        echo "$*" >> "$HOME/ssh.log"
        for a; do last=$a; done
        [ -z "''${NO_SSH:-}" ] || exit 255
        [ "$last" != true ] || exit 0
        # A clean environment, as over SSH (with the tests' switches).
        exec env -i HOME="$HOME" PATH="${kubectl}/bin:${node}/bin:$PATH" \
          NO_PODS="''${NO_PODS:-}" STOPPED="''${STOPPED:-}" NO_UNIT="''${NO_UNIT:-}" SERVICE_VAR="''${SERVICE_VAR:-}" \
          ${pkgs.bash}/bin/bash -c "$last"
      '';
      inherit
        (
          (mkTools {
            vars = lib.recursiveUpdate baseVars { nodes.tmaster.address = "192.168.1.10"; };
          })
        )
        exec
        ;
    in
    testLib.mkSandboxTest {
      name = "exec";
      runtimeInputs = [
        exec
        pkgs.gnugrep
        pkgs.util-linux
      ];
      setup = "mkdir repo && cd repo && touch flake.nix vars.nix && export NIXLAB_APPS_DATA=${native} NIXLAB_SSH=${ssh}/bin/fake-ssh";
      steps = [
        {
          desc = "an app on Kubernetes: kubectl exec on a master, into its Deployment and its container";
          succeed = "nixlab-exec --dry-run k8sapp printenv HOME > out && grep -F 'over SSH as ci@192.168.1.10:' out && grep -F 'export KUBECONFIG=/etc/rancher/k3s/k3s.yaml;' out && grep -F 'exec kubectl -n k8sapp exec -i deploy/k8sapp -c k8sapp -- printenv HOME' out";
        }
        {
          desc = "a webApp with a sidecar and an init container: the app's own container";
          succeed = "NIXLAB_APPS_DATA=${k8s} nixlab-exec -n web true | grep -F 'kubectl -n web exec -i deploy/web -c web -- true'";
        }
        {
          desc = "a StatefulSet: sts/<name>, its container named like the app (not the first)";
          succeed = "NIXLAB_APPS_DATA=${k8s} nixlab-exec -n db true | grep -F 'kubectl -n db exec -i sts/db -c db -- true'";
        }
        {
          desc = "one command: its output, its exit status, stdin piped through (no terminal)";
          succeed = "[ \"$(echo piped | nixlab-exec k8sapp cat)\" = piped ] && { nixlab-exec k8sapp sh -c 'exit 3'; [ $? = 3 ]; } && ! grep -- ' -t ' $HOME/ssh.log && ! grep -- '-it' $HOME/kubectl.log";
        }
        {
          desc = "arguments keep their quoting";
          succeed = "[ \"$(nixlab-exec k8sapp printf '%s|' 'a b' \"c'd\")\" = \"a b|c'd|\" ]";
        }
        {
          desc = "a terminal: -t for ssh, -it for kubectl";
          succeed = "script -qec 'nixlab-exec k8sapp true' /dev/null && grep -- ' -t ci@192.168.1.10 ' $HOME/ssh.log && grep -F 'exec -it deploy/k8sapp' $HOME/kubectl.log";
        }
        {
          desc = "no command: a shell (bash if there is one, else sh)";
          succeed = "nixlab-exec -n k8sapp | grep -F -- '-- sh -c command\\ -v\\ bash' && [ \"$(echo 'echo $0' | nixlab-exec k8sapp)\" = bash ]";
        }
        {
          desc = "no pods running: it says so";
          succeed = "! NO_PODS=1 nixlab-exec k8sapp true 2>err && grep -F 'k8sapp has no pods running (k8sapp, deploy/k8sapp): nixlab status' err";
        }
        {
          desc = "no master answers: a clear error";
          succeed = "! NO_SSH=1 nixlab-exec k8sapp true 2>err && grep -F 'No master answered over SSH (192.168.1.10)' err";
        }
        {
          desc = "a Podman app: podman exec on its node";
          succeed = "nixlab-exec -n whoami ls / | grep -F 'exec sudo podman exec -i whoami ls /' && [ \"$(nixlab-exec whoami echo hi)\" = hi ] && grep -F 'podman exec -i whoami echo hi' $HOME/podman.log";
        }
        {
          desc = "a NixOS-module app: on its node, inside its unit's main process (its user, namespaces, environment)";
          succeed = "nixlab-exec -n kuma id > out && grep -F 'over SSH as ci@192.168.1.10:' out && grep -F 'sudo bash -c' out && grep -F ' bash uptime-kuma.service kuma tmaster id' out";
        }
        {
          desc = "it runs there: its MainPID entered as its user, with its environment and the node's commands";
          succeed = "[ \"$(SERVICE_VAR=from-the-service nixlab-exec kuma printenv SERVICE_VAR)\" = from-the-service ] && grep -F 'systemctl show -p MainPID --value uptime-kuma.service' $HOME/systemctl.log && grep -E 'nsenter -t [0-9]+ -a -r -w -S follow -G follow /run/current-system/sw/bin/env -i .*PATH=.*:/run/wrappers/bin:/run/current-system/sw/bin (TERM=[^ ]* )?printenv SERVICE_VAR$' $HOME/nsenter.log";
        }
        {
          desc = "a NixOS-module app that isn't running: it says so";
          succeed = "! STOPPED=1 nixlab-exec kuma true 2>err && grep -F 'kuma is not running on tmaster (uptime-kuma.service)' err";
        }
        {
          desc = "a NixOS-module app without a unit nixlab can name (Nextcloud's): as root on its node, no nsenter";
          succeed = "rm -f $HOME/nsenter.log; [ \"$(NO_UNIT=1 nixlab-exec kuma echo as-root 2>err)\" = as-root ] && grep -F 'kuma has no unit uptime-kuma.service on tmaster: as root there' err && ! test -e $HOME/nsenter.log";
        }
        {
          desc = "an unknown app: refused, with the lab's apps";
          succeed = "! nixlab-exec nope 2>err && grep -F 'No app named \"nope\"' err && grep -x '  kuma' err && grep -x '  whoami' err && grep -x '  k8sapp' err";
        }
      ];
    };
  # Replacing the age key (two steps; the old one goes only once pushed).
  tool-rekey = import ../rekey.nix {
    inherit pkgs testLib;
    tools = {
      inherit (tools) init secrets;
      inherit ((mkTools { vars = baseVars; })) rekey;
    };
  };
  # An existing lab's migration to the cluster's own age key.
  tool-split-key = import ../split-key.nix {
    inherit pkgs testLib;
    inherit (tools) secrets;
  };
  # nixlab <command> runs nixlab-<command>; help lists them; old names stay.
  cli = testLib.mkSandboxTest {
    name = "cli";
    runtimeInputs = [
      tools.nixlab
      tools.wake
      pkgs.gnugrep
    ];
    setup = "mkdir repo && cd repo && touch flake.nix vars.nix";
    steps = [
      {
        desc = "nixlab help lists every command";
        succeed = "nixlab help > out && for c in init doctor install add-node netboot reinstall unlock wake upgrade status exec new-app move-app add-wg-user secrets rekey render update; do grep -qE \"^  $c \" out || exit 1; done";
      }
      {
        desc = "no command: the list";
        succeed = "nixlab | grep -c 'nixlab <command>' >/dev/null";
      }
      {
        desc = "a command's --help: its usage";
        succeed = "nixlab rekey --help | grep -c '^Usage: nixlab rekey' >/dev/null";
      }
      {
        desc = "an unknown command is refused";
        succeed = "! nixlab nosuch 2>err && grep -c 'no command' err >/dev/null";
      }
      {
        desc = "nixlab wake runs nixlab-wake (same exit code)";
        succeed = "set +e; nixlab wake >/dev/null 2>&1; a=$?; nixlab-wake >/dev/null 2>&1; b=$?; [ $a = 2 ] && [ $a = $b ]";
      }
    ];
  };
  # The install tool (with the test nodes: the template has none yet).
  tool-install = import ../install.nix {
    inherit pkgs testLib;
    inherit ((mkTools { vars = baseVars; })) install;
  };
  # The template's placeholder SSH key: install refuses, before touching anything.
  tool-install-placeholder-key = testLib.mkSandboxTest {
    name = "install-placeholder-key";
    runtimeInputs = [
      (mkTools {
        vars = baseVars // {
          inherit (templateVars) clusterSshKey;
        };
      }).install
      pkgs.gnugrep
    ];
    setup = "mkdir repo && cd repo && touch flake.nix vars.nix";
    steps = [
      {
        desc = "install refuses the placeholder key, and says how to fix it";
        succeed = "! nixlab-install tmaster root@10.0.0.9 --dry-run 2> err; grep -q \"still the template's placeholder\" err && grep -q 'id_ed25519.pub' err";
      }
    ];
  };
  # The template's example names nodes apart from their hostnames, and a
  # node may get encrypt = true after init ran: the tools take either name,
  # and a rerun of init adds the disk passphrase.
  tool-node-names =
    let
      renamed = mkTools {
        secretsData = templateSecretsData;
        vars = baseVars // {
          nodes = renamedNodes.replace.nodes // {
            master = renamedNodes.replace.nodes.master // {
              wakeOnLan = {
                interface = "enp1s0";
                mac = "aa:bb:cc:dd:ee:ff";
              };
            };
          };
        };
      };
    in
    testLib.mkSandboxTest {
      name = "node-names";
      runtimeInputs = [
        tools.init
        renamed.unlock
        renamed.install
        renamed.reinstall
        renamed.wake
        pkgs.sops
        pkgs.gnugrep
      ];
      setup = "cp -r ${../../template} repo && chmod -R u+w repo && cd repo";
      steps = [
        {
          desc = "init, before any node is encrypted";
          succeed = "printf 'pw-test-1\\npw-test-1\\n' | nixlab-init >/dev/null";
        }
        {
          desc = "no disk passphrase yet";
          fail = "SOPS_AGE_KEY_FILE=$HOME/.config/sops/age/keys.txt sops -d --extract '[\"disk_encryption_passphrase\"]' secrets.yaml >/dev/null 2>&1";
        }
        {
          desc = "a rerun of init, now with an encrypted node, adds it";
          succeed = "${renamed.init}/bin/nixlab-init </dev/null | grep -c 'added disk_encryption_passphrase' >/dev/null && SOPS_AGE_KEY_FILE=$HOME/.config/sops/age/keys.txt sops -d --extract '[\"disk_encryption_passphrase\"]' secrets.yaml | grep -cE '^[0-9a-f]{64}$' >/dev/null";
        }
        {
          desc = "unlock takes the hostname";
          succeed = "nixlab-unlock mymaster --dry-run | grep -c \"master's boot stage\" >/dev/null";
        }
        {
          desc = "install takes the hostname";
          succeed = "nixlab-install mymaster root@192.0.2.1 --dry-run | grep -c 'repo#master ' >/dev/null";
        }
        {
          desc = "reinstall takes the hostname (the only master: refused without --new-cluster)";
          succeed = "! nixlab-reinstall mymaster --dry-run 2>err && grep -c 'only master' err >/dev/null";
        }
        {
          desc = "wake takes the hostname";
          succeed = "nixlab-wake mymaster 2>&1 | grep -vc 'no wakeOnLan' >/dev/null";
        }
      ];
    };
  # Remote unlock of an encrypted node (tmaster encrypted here).
  tool-unlock = import ../unlock.nix {
    inherit pkgs testLib;
    inherit ((mkTools { vars = lib.recursiveUpdate baseVars { nodes.tmaster.encrypt = true; }; }))
      unlock
      ;
  };
  # The remote reinstall (a stub installer image: the real one is big).
  tool-reinstall = import ../reinstall.nix {
    inherit pkgs testLib;
    inherit
      (
        (mkTools {
          vars = baseVars;
          installerImage =
            pkgs.runCommand "installer-stub" { }
              "mkdir $out && touch $out/bzImage $out/initrd && echo init=/stub > $out/cmdline";
        })
      )
      reinstall
      ;
  };
  # --new-cluster with per-app backups: back everything up first, restore it
  # into the new cluster as of then.
  tool-reinstall-new-cluster = testLib.mkSandboxTest {
    name = "reinstall-new-cluster";
    runtimeInputs = [
      (mkTools {
        vars = lib.recursiveUpdate baseVars {
          backups = {
            target = "s3://homelab-backup@auto/longhorn";
            s3Endpoint = "https://r2.example.com";
            apps.enable = true;
          };
        };
        installerImage =
          pkgs.runCommand "installer-stub" { }
            "mkdir $out && touch $out/bzImage $out/initrd && echo init=/stub > $out/cmdline";
      }).reinstall
      pkgs.gnugrep
    ];
    setup = "mkdir repo && cd repo && touch flake.nix vars.nix";
    steps = [
      {
        desc = "every volume is backed up before the old cluster goes, fresh database dumps included";
        succeed = "nixlab-reinstall tmaster --new-cluster --dry-run | grep -c 'back up every volume now (per-app backups, and fresh dumps of the databases' >/dev/null";
      }
      {
        desc = "and restored into the new cluster as of that time (its first backups are of empty volumes)";
        succeed = "nixlab-reinstall tmaster --new-cluster --dry-run | grep -c 'nixlab-restore-all --as-of' >/dev/null";
      }
    ];
  };
  # An encrypted node: the passphrase from secrets.yaml formats the disk.
  tool-install-encrypted = testLib.mkSandboxTest {
    name = "install-encrypted";
    runtimeInputs = [
      (mkTools { vars = lib.recursiveUpdate baseVars { nodes.tworker.encrypt = true; }; }).install
    ]
    ++ (with pkgs; [
      age
      sops
      gnugrep
    ]);
    setup = ''
      mkdir repo && cd repo && touch flake.nix vars.nix
      mkdir -p $HOME/.config/sops/age && age-keygen -o $HOME/.config/sops/age/keys.txt 2>/dev/null
    '';
    steps = [
      {
        desc = "no recovery passphrase in secrets.yaml: refused";
        fail = "nixlab-install tworker root@10.0.0.9 --dry-run >/dev/null 2>&1";
      }
      {
        desc = "with one";
        succeed = "printf 'disk_encryption_passphrase: test-passphrase\\n' | sops -e --age \"$(age-keygen -y $HOME/.config/sops/age/keys.txt)\" --input-type yaml --output-type yaml /dev/stdin > secrets.yaml";
      }
      {
        desc = "it formats the disk with it (only in the installer's /tmp)";
        succeed = "nixlab-install tworker root@10.0.0.9 --dry-run | grep -c -- '--disk-encryption-keys /tmp/disk.key ' >/dev/null";
      }
      {
        desc = "and enrolls the TPM before rebooting";
        succeed = "nixlab-install tworker root@10.0.0.9 --dry-run | grep -c 'TPM enrolled to unlock it' >/dev/null";
      }
      {
        desc = "an unencrypted node doesn't need a passphrase";
        succeed = "nixlab-install tmaster root@10.0.0.9 --dry-run | grep -vc -- --disk-encryption-keys >/dev/null";
      }
    ];
  };

  # Every tool is a command of the nixlab CLI.
  tools-cli = expect "tools-cli" [
    (is (
      builtins.attrNames (removeAttrs tools ([ "nixlab" ] ++ map (c: c.name) tools.nixlab.commands))
      == [ ]
    ) "every tool is a nixlab command (tools/default.nix cliCommands)")
  ];
}
