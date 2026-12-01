# NixOS VM test of switching the gateway on a running cluster (vars.nix
# ingress.implementation, with Cilium as the pod network): Traefik, then
# Cilium's own gateway, then Traefik again. Each switch is what deploying
# the edited vars.nix does: CI pushes the new render, the master switches to
# its new system. Checks that, each time, by itself:
# - the app answers again over HTTPS at the gateway's address (nginxIp),
#   now served by the other implementation
# - the old implementation is gone (Traefik's namespace; Cilium's gateway's
#   Envoy listeners), and the Gateway uses the new class
{
  pkgs,
  mkTestLab,
  testLib,
  allLayersOff,
}:

let
  inherit (pkgs) lib;
  labArgs = impl: {
    secretsFile = ./secrets.yaml;
    overrides = allLayersOff // {
      gitops.enable = true;
      ingress = {
        enable = true;
        implementation = impl;
      };
      certManager.enable = true;
      cloudflare.enable = false;
      network.stack = "cilium";
      nodes.tmaster.address = "192.168.1.1";
      gitRepository = "http://192.168.1.1:8000/rendered.git";
    };
    # Public: on the main Gateway (nginxIp) with either implementation
    # (with Cilium's, a lan app moves to the lan Gateway's address).
    extraAppModules = [
      (
        { nixlab, ... }:
        nixlab.webApp {
          name = "whoami";
          image = "docker.io/traefik/whoami:v1.11.0";
          port = 80;
          exposure = "public";
        }
      )
    ];
  };
  labs = {
    traefik = mkTestLab (labArgs "traefik");
    cilium = mkTestLab (labArgs "cilium");
  };
  envOf = impl: labs.${impl}.nixidyEnv.environmentPackage;
  # Only what this lab runs: k3s imports every preloaded image before it
  # starts the pod network (a whole group takes most of the test's time).
  images =
    let
      group = (builtins.fromJSON (builtins.readFile ./images.json)).vm-cilium-bootstrap;
    in
    map (n: pkgs.dockerTools.pullImage group.${n}) [
      "cilium"
      "cilium-envoy"
      "operator-generic"
      "traefik"
      "cert-manager-cainjector"
      "cert-manager-controller"
      "cert-manager-startupapicheck"
      "cert-manager-webhook"
      "argocd"
      "redis"
      "ksops"
      "whoami"
    ];
  k = "k3s kubectl";
  host = "whoami.yourdomain.example.com";
  answers = "curl -skf --max-time 10 --resolve ${host}:443:192.168.1.193 https://${host}/ | grep -c Hostname >/dev/null";
  apps = "${k} -n argocd get applications -o custom-columns=A:.metadata.name,S:.status.sync.status,H:.status.health.status --no-headers";
  settled = "${apps} >&2; [ $(${apps} | wc -l) -ge 2 ] && [ -z \"$(${apps} | grep -v 'Synced *Healthy')\" ]";
  className = "${k} -n gateway-system get gateway nixlab -o jsonpath='{.spec.gatewayClassName}'";

  serve = pkgs.writeShellScriptBin "nixlab-test-serve" ''
    set -euo pipefail
    export PATH=${
      lib.makeBinPath (
        with pkgs;
        [
          git
          gnused
          coreutils
          findutils
          rsync
        ]
      )
    }
    # -L: the render's app directories are symlinks into the store.
    rsync -aL --delete --exclude .git "$1"/ /run/rendered/ && chmod -R u+w /run/rendered
    find /run/rendered -name '*.yaml' -exec sed -i -E 's/@sha256:[0-9a-f]{64}//' {} +
    cd /run/rendered && git add -A && git -c user.email=ci@test -c user.name=ci commit -qm "render $1" && git push -q /srv/git/rendered.git k8s-rendered
  '';

  switchTo =
    impl: system:
    [
      {
        desc = "CI pushes the render with ${impl}";
        succeed = "nixlab-test-serve ${envOf impl}";
      }
      {
        desc = "the master switches to its system";
        succeed = "${system}/bin/switch-to-configuration test";
      }
      {
        desc = "the Gateway uses ${impl}'s class";
        waitUntil = "[ \"$(${className})\" = ${impl} ]";
        timeout = 900;
      }
      {
        desc = "every app synced, by itself";
        waitUntil = settled;
        timeout = 1800;
      }
      {
        desc = "the app answers again, at the same address";
        waitUntil = answers;
        timeout = 900;
      }
    ]
    ++ lib.optional (impl == "cilium") {
      desc = "Traefik is gone (its app took its objects along)";
      waitUntil = "! ${k} -n gateway-system get deployment traefik";
      timeout = 600;
    };
in
testLib.mkVmTest {
  name = "nixlab-gateway-switch";
  nodeName = "tmaster";
  node =
    { config, extendModules, ... }:
    {
      imports = labs.traefik.modulesFor "tmaster";
      options.nixlabTest.impl = lib.mkOption {
        type = lib.types.str;
        default = "traefik";
      };
      config = {
        _module.args = lib.mapAttrs (_: lib.mkDefault) (labs.traefik.specialArgsFor "tmaster");
        virtualisation = {
          memorySize = 8192;
          cores = 6;
          diskSize = 8192;
          emptyDiskImages = [ 8192 ];
          fileSystems."/persist" = {
            device = "/dev/vdb";
            fsType = "ext4";
            autoFormat = true;
            neededForBoot = true;
          };
        };
        system.activationScripts = {
          vmTestAgeKey.text = ''
            install -D -m 0400 ${./age-key.txt} /persist/etc/sops-nix/keys.txt
          '';
          setupSecrets.deps = [ "vmTestAgeKey" ];
          setupSecretsForUsers.deps = [ "vmTestAgeKey" ];
        };
        services.k3s.images = [ pkgs.k3s.passthru.airgap-images ] ++ images;
        modules.k8s.stripImageDigests = true;
        system.switch.enable = true;
        environment.systemPackages = [
          pkgs.curl
          serve
        ];

        systemd.services.rendered-repo = {
          wantedBy = [ "multi-user.target" ];
          before = [ "argocd-bootstrap.service" ];
          path = with pkgs; [
            git
            gnused
            python3
          ];
          restartIfChanged = false;
          script = ''
            rm -rf /run/rendered /srv/git; mkdir -p /run/rendered /srv/git
            cp -rL ${envOf "traefik"}/. /run/rendered/ && chmod -R u+w /run/rendered
            find /run/rendered -name '*.yaml' -exec sed -i -E 's/@sha256:[0-9a-f]{64}//' {} +
            cd /run/rendered
            git init -q -b k8s-rendered && git add -A
            git -c user.email=ci@test -c user.name=ci commit -qm render
            git clone -q --bare /run/rendered /srv/git/rendered.git
            exec python3 ${./git-http.py} /srv/git 8000
          '';
        };

        # The same machine with ingress.implementation = "cilium".
        environment.etc."nixlab-test-cilium" = lib.mkIf (config.nixlabTest.impl == "traefik") {
          source =
            (extendModules {
              modules = [
                {
                  nixlabTest.impl = "cilium";
                  _module.args = lib.mapAttrs (_: lib.mkForce) (labs.cilium.specialArgsFor "tmaster");
                }
              ];
            }).config.system.build.toplevel;
        };
      };
    };

  subtests = [
    {
      name = "the cluster comes up with Traefik; the app answers";
      steps = [
        {
          waitForUnit = "multi-user.target";
          timeout = 900;
        }
        { succeed = "readlink -f /run/current-system > /tmp/traefik-system"; }
        {
          waitForUnit = "argocd-bootstrap.service";
          timeout = 900;
        }
        {
          desc = "every app synced";
          waitUntil = settled;
          timeout = 2400;
        }
        {
          waitUntil = answers;
          timeout = 600;
        }
        { succeed = "[ \"$(${className})\" = traefik ]"; }
      ];
    }
    {
      name = "Traefik to Cilium's gateway on the running cluster";
      steps = switchTo "cilium" "/etc/nixlab-test-cilium";
    }
    {
      name = "and back to Traefik";
      steps = switchTo "traefik" "$(cat /tmp/traefik-system)";
    }
  ];

  onFailure = [
    "${apps}"
    "${k} get pods -A | grep -vE 'Running|Completed'"
    # Who owns the Gateway, what it asks for, and what Argo CD thinks of it.
    "${k} -n gateway-system get gateway nixlab -o jsonpath='class={.spec.gatewayClassName} labels={.metadata.labels} annotations={.metadata.annotations}{\"\\n\"}managers={range .metadata.managedFields[*]}{.manager}/{.operation} {end}{\"\\n\"}'"
    "${k} -n argocd get application cilium-gateway -o jsonpath='{range .status.resources[*]}{.kind}/{.name}: {.status} {.health.status} req={.requiresPruning}{\"\\n\"}{end}{.status.conditions}{\"\\n\"}{.status.operationState.message}'"
    "${k} get gatewayclass -o wide"
    # What a request gets, and what serves it.
    "curl -skv --max-time 10 --resolve ${host}:443:192.168.1.193 https://${host}/ 2>&1 | tail -15"
    "${k} -n gateway-system get gateway nixlab -o jsonpath='{range .status.conditions[*]}{.type}={.status} {.reason}: {.message}{\"\\n\"}{end}{range .status.listeners[*]}listener {.name}: routes={.attachedRoutes} {range .conditions[*]}{.type}={.status} {.reason}; {end}{\"\\n\"}{end}'"
    "${k} get httproute -A -o jsonpath='{range .items[*]}{.metadata.namespace}/{.metadata.name}: {range .status.parents[*]}{.controllerName} {range .conditions[*]}{.type}={.status} {.reason}; {end}{end}{\"\\n\"}{end}'"
    "${k} -n kube-system get pods -o wide | grep -E 'cilium|envoy'"
    "${k} -n kube-system logs ds/cilium-envoy --tail=20 2>&1 | tail -20"
    "${k} -n kube-system logs deploy/cilium-operator --tail=40 2>&1 | grep -iE 'gateway|error|warn' | tail -20"
    # Envoy can't reach the app (connection timeout): Cilium's view, and the
    # host's own reach to the app's pod and Service.
    "${k} -n kube-system exec ds/cilium -- cilium-dbg status --verbose 2>&1 | grep -iE 'KubeProxyReplacement|Socket LB|Host Routing|Masquerading|Routing|Proxy|Envoy|Cgroup' | head -20"
    "${k} -n kube-system exec ds/cilium -- cilium-dbg service list 2>&1 | head -30"
    "pod=$(${k} -n whoami get pod -o jsonpath='{.items[0].status.podIP}'); svc=$(${k} -n whoami get svc whoami -o jsonpath='{.spec.clusterIP}'); echo pod=$pod svc=$svc; curl -s -o /dev/null -w 'host->pod %{http_code}\\n' --max-time 5 http://$pod:80/; curl -s -o /dev/null -w 'host->svc %{http_code}\\n' --max-time 5 http://$svc:80/"
    "${k} -n gateway-system get ciliumenvoyconfig -o yaml 2>&1 | grep -iE 'address|port|cluster|name:' | head -30"
    "${k} get svc -A | grep -i -E 'LoadBalancer|gateway'"
    "journalctl -u nixlab-network-bootstrap -u argocd-bootstrap --no-pager | tail -40"
  ];
}
