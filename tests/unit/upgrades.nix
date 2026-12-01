# What keeps an upgrade from getting stuck on the cluster: workloads'
# selectors (immutable in Kubernetes) stay the same from release to release,
# and the master recreates a workload whose selector a release changed.
{
  expect,
  is,
  labs,
  lib,
  master,
  mkTestLab,
  object,
  pkgs,
  testLib,
}:

{
  # nixlab.webApp's selector is its name label only, whatever else it's
  # given (labels, volumes, a NixOS image's), so an app's Deployment can be
  # updated in place by every later release. A change here would leave
  # every upgraded lab's Deployments stuck ("spec.selector: field is
  # immutable"): don't.
  web-app-selector =
    let
      lab = mkTestLab {
        extraAppModules = [
          (
            { nixlab, ... }:
            nixlab.webApp {
              name = "blog";
              image = "docker.io/library/nginx:1.29";
              port = 80;
              storage."/data" = "1Gi";
              labels.team = "web";
              replicas = 2;
            }
          )
        ];
      };
      selectorOf = l: app: (object l app "Deployment" app).spec.selector;
      serviceOf = l: app: (object l app "Service" app).spec.selector;
      stable = app: { matchLabels."app.kubernetes.io/name" = app; };
    in
    expect "web-app-selector" [
      (is
        (
          selectorOf lab "blog" == stable "blog"
          && serviceOf lab "blog" == { "app.kubernetes.io/name" = "blog"; }
          && (object lab "blog" "Deployment" "blog").spec.template.metadata.labels.team == "web"
        )
        "a webApp's selector is app.kubernetes.io/name = <name> only (its own labels on the pods, not in it)"
      )
      (is (
        selectorOf labs.catalog-k8s "jellyfin" == stable "jellyfin"
      ) "so is a catalog app's in a NixOS image (its nixlab.dev/kind label isn't in it)")
    ];

  # The master's nixlab-changed-selectors against a fake cluster: a
  # Deployment whose selector the render changed (the built-in Nextcloud's
  # chart, replaced by the catalog's at the same name) is deleted, to be
  # created anew; one with the same selector (in another key order), one
  # not there yet, and a failing query are left alone.
  changed-selectors =
    let
      deployment = ns: name: selector: {
        apiVersion = "apps/v1";
        kind = "Deployment";
        metadata = {
          inherit name;
          namespace = ns;
        };
        spec.selector.matchLabels = selector;
      };
      render = pkgs.linkFarm "render" (
        map
          (o: {
            name = "${o.metadata.namespace}/Deployment-${o.metadata.name}.yaml";
            path = pkgs.writeText "${o.metadata.name}.yaml" (builtins.toJSON o);
          })
          [
            (deployment "nextcloud" "nextcloud" { "app.kubernetes.io/name" = "nextcloud"; })
            (deployment "same" "same" {
              "app.kubernetes.io/name" = "same";
              "app.kubernetes.io/instance" = "same";
            })
            (deployment "new" "new" { "app.kubernetes.io/name" = "new"; })
            (deployment "down" "down" { "app.kubernetes.io/name" = "down"; })
          ]
      );
      kubectl = pkgs.writeShellScriptBin "kubectl" ''
        case "$*" in
          *"-n nextcloud get Deployment nextcloud"*) echo '{"spec":{"selector":{"matchLabels":{"app.kubernetes.io/component":"app","app.kubernetes.io/instance":"nextcloud","app.kubernetes.io/name":"nextcloud"}}}}' ;;
          *"-n same get Deployment same"*) echo '{"spec":{"selector":{"matchLabels":{"app.kubernetes.io/instance":"same","app.kubernetes.io/name":"same"}}}}' ;;
          *"-n new get"*) ;;
          *"-n down get"*) echo "connection refused" >&2; exit 1 ;;
          *delete*) echo "$*" >> deleted ;;
        esac
      '';
    in
    testLib.mkSandboxTest {
      name = "changed-selectors";
      runtimeInputs = [
        (import ../../modules/nixos/cluster/changed-selectors.nix { inherit pkgs render kubectl; })
        pkgs.gnugrep
        pkgs.coreutils
      ];
      setup = "touch deleted";
      steps = [
        {
          desc = "it runs, and says why it deletes";
          succeed = "nixlab-changed-selectors | grep -q 'Deployment nextcloud/nextcloud: its selector changed'";
        }
        {
          desc = "the Deployment whose selector changed is deleted";
          succeed = "grep -q -- '-n nextcloud delete Deployment nextcloud' deleted";
        }
        {
          desc = "nothing else: the same selector, one not there, a failed query";
          succeed = "[ \"$(wc -l < deleted)\" = 1 ]";
        }
      ];
    };

  # The unit on the masters: at boot and whenever the render changes.
  changed-selectors-unit =
    let
      unit = (master labs.default).systemd.services.nixlab-changed-selectors;
    in
    expect "changed-selectors-unit" [
      (is (
        lib.elem "multi-user.target" unit.wantedBy
        && unit.restartTriggers == [ labs.default.nixidyEnv.environmentPackage ]
        && lib.hasInfix "nixlab-changed-selectors" unit.script
      ) "on the master: at boot, and again when the render changes")
    ];
}
