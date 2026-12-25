# NixOS VM test of NixOS images (lib/oci.nix): a catalog app without a
# Kubernetes side of its own (Nextcloud), allowed on Kubernetes
# (apps.nextcloud.nixosImage = true), on one k3s node with the gateway and
# cert-manager. Its image is built on the node and imported by k3s. Checks:
# - the node's containerd has the runtime (a k3s drop-in) and the cluster
#   the RuntimeClass nixlab-systemd; the pod runs with it, labelled
#   nixlab.dev/kind: nixos-image, unprivileged (no privilege escalation,
#   the default capabilities plus only CAP_SYS_ADMIN/CAP_SETPCAP: what
#   systemd needs just to keep running as a non-root unit, not to set up
#   anything real)
# - systemd is PID 1 in the pod and the system is up (no failed unit), its
#   journal on the pod's console (kubectl logs)
# - the app answers over HTTPS through the gateway
# - a timer fires (Nextcloud's database dump, 15 minutes after boot)
# - a deleted pod stops cleanly (systemd on SIGRTMIN+3, well within its
#   grace period) and its replacement has the data
# - a dead service restarts the pod (its liveness probe)
# - a missing image switches the node by itself: with the image gone, the
#   node's timer (nixlab-image-upgrade) starts its upgrade to main's new
#   commit, at once and switch only (stand-ins for the build: the switch
#   imports the image again), and the pod runs again
# The image path isn't run anywhere else: this is its end-to-end check.
{
  allPodsReady,
  pkgs,
  images,
  k,
  mkVmLab,
  mkVmTest,
  vmNode,
  allLayersOff,
}:

let
  inherit (pkgs) lib;
  lab = mkVmLab {
    overrides = allLayersOff // {
      metallb.enable = true;
      ingress.enable = true;
      certManager.enable = true;
      # (The test network's only machine: .1.)
      nodes.tmaster.address = "192.168.1.1";
      apps.nextcloud = {
        enable = true;
        nixosImage = true;
        # Its own default is "vpn" (the VPN isn't on in this test): lan.
        exposure = "lan";
      };
    };
  };
  ns = "${k} -n nextcloud";
  inPod = cmd: "${ns} exec deploy/nextcloud -- ${cmd}";
  sysctl = "/run/current-system/sw/bin/systemctl";
  journal = "/run/current-system/sw/bin/journalctl";
  ip = "192.168.1.193"; # gateway.address: the gateway (MetalLB)
  host = "nextcloud.yourdomain.example.com";
  listener = "https-${lib.replaceStrings [ "." ] [ "-" ] host}";
  https = "curl -sS --max-time 10 --cacert /tmp/ca.crt --resolve ${host}:443:${ip} https://${host}/status.php";
  pod = "${ns} get pod -l app.kubernetes.io/name=nextcloud";
  # The pod's restarts (its liveness probe).
  restarts = "${pod} -o jsonpath='{.items[0].status.containerStatuses[0].restartCount}'";
  # Stand-ins for the upgrade's build (gate.nix's commands): main is at the
  # commit in /run/test-main (c0 until a step moves it on); a switch imports
  # Nextcloud's image again, as the real one makes k3s import it.
  upgradeStubs =
    { config, ... }:
    {
      modules.autoUpgrade.testOverrides = {
        nix = pkgs.writeShellScriptBin "nix" ''
          printf '{"revision": "%s"}\n' "$(cat /run/test-main 2>/dev/null || echo c0)"
        '';
        nixos-rebuild = pkgs.writeShellScriptBin "nixos-rebuild" ''
          echo "$*" >> /run/test-rebuild.log
          [ "$1" = switch ] || exit 0
          for f in ${
            lib.concatMapStringsSep " " toString (
              lib.filter (i: lib.hasInfix "nextcloud" (i.name or "")) config.services.k3s.images
            )
          }; do
            /run/current-system/sw/bin/k3s ctr -n k8s.io images import "$f"
          done
        '';
      };
    };
in
mkVmTest {
  name = "nixlab-nixos-images";
  inherit lab;

  node = {
    imports = [
      (vmNode lab "tmaster" {
        memory = 5120;
        cores = 4;
        diskSize = 12288;
        persist = 12288;
        # The platform's images; Nextcloud's is built here (mkNixlab adds it).
        images = builtins.attrValues images.vm-native-app;
      })
      upgradeStubs
    ];
    networking.firewall.allowedTCPPorts = [ 7946 ];
    networking.firewall.allowedUDPPorts = [ 7946 ];
    modules.k8s.stripImageDigests = true;
    environment.systemPackages = [ pkgs.curl ];
  };

  subtests = [
    {
      name = "the node has the runtime, the cluster its RuntimeClass, k3s the image";
      steps = [
        { waitForUnit = "k3s.service"; }
        {
          waitUntil = "${k} get nodes | grep -w Ready";
          timeout = 900;
        }
        {
          desc = "the containerd drop-in: runc with a writable cgroup";
          succeed = "grep -c 'cgroup_writable = true' /var/lib/rancher/k3s/agent/etc/containerd/config-v3.toml.d/50-nixlab-systemd.toml >/dev/null";
        }
        {
          desc = "the RuntimeClass nixlab-systemd, with its handler";
          waitUntil = "[ \"$(${k} get runtimeclass nixlab-systemd -o jsonpath='{.handler}')\" = nixlab-systemd ]";
          timeout = 900;
        }
        {
          desc = "k3s imported Nextcloud's image";
          waitUntil = "k3s ctr -n k8s.io images ls -q | grep -c nixlab-catalog/nextcloud >/dev/null";
          timeout = 600;
        }
      ];
    }
    {
      name = "Nextcloud boots under systemd in an unprivileged pod";
      steps = [
        {
          waitUntil = "${ns} rollout status deploy/nextcloud --timeout=10s";
          timeout = 900;
        }
        {
          desc = "the pod runs with the RuntimeClass, labelled as a NixOS image";
          succeed = "[ \"$(${pod} -o jsonpath='{.items[0].spec.runtimeClassName}')\" = nixlab-systemd ] && [ \"$(${ns} get deploy nextcloud -o jsonpath='{.metadata.labels.nixlab\\.dev/kind}')\" = nixos-image ]";
        }
        {
          desc = "not privileged, no privilege escalation";
          succeed = "${pod} -o jsonpath='{.items[0].spec.containers[0].securityContext}' | grep -c '\"allowPrivilegeEscalation\":false' >/dev/null && ! ${pod} -o yaml | grep -q 'privileged: true'";
        }
        {
          desc = "systemd is PID 1";
          succeed = "${inPod "/run/current-system/sw/bin/readlink /proc/1/exe"} | grep -c '/lib/systemd/systemd$' >/dev/null";
        }
        {
          desc = "with the default capabilities plus CAP_SYS_ADMIN (and CAP_SETPCAP, already default: modules/apps/catalog.nix's fallbackImage), and no new privileges";
          succeed = "${inPod "/run/current-system/sw/bin/cat /proc/1/status"} > /tmp/status; grep -E '^NoNewPrivs:\\s+1' /tmp/status && grep -E '^CapEff:\\s+00000000a82425fb' /tmp/status";
        }
        {
          desc = "the system is up: no failed unit";
          waitUntil = "[ \"$(${inPod "${sysctl} is-system-running"})\" = running ]";
          timeout = 300;
        }
        {
          desc = "the journal is on the pod's console (kubectl logs)";
          succeed = "${ns} logs deploy/nextcloud | grep -c 'Reached target Multi-User System' >/dev/null";
        }
      ];
    }
    {
      name = "Nextcloud answers over HTTPS through the gateway";
      steps = [
        {
          waitUntil = "${k} -n gateway-system rollout status deploy/traefik --timeout=10s";
          timeout = 600;
        }
        {
          waitUntil = "${k} -n gateway-system wait --for=condition=Ready certificate/${listener} --timeout=10s";
          timeout = 900;
        }
        {
          waitUntil = "${k} -n gateway-system get svc traefik -o jsonpath='{.status.loadBalancer.ingress[0].ip}' | grep -x ${ip}";
          timeout = 300;
        }
        {
          succeed = "${k} -n gateway-system get secret ${listener} -o jsonpath='{.data.ca\\.crt}' | base64 -d > /tmp/ca.crt";
        }
        {
          desc = "its health path answers";
          waitUntil = "${https} | grep -c '\"installed\":true' >/dev/null";
          timeout = 300;
        }
      ];
    }
    (allPodsReady { })
    {
      name = "a timer fires";
      steps = [
        {
          desc = "its database dump's timer (OnBootSec: 15 minutes after boot) ran its service";
          waitUntil = "${inPod "${journal} -u nextcloud-dump.service --no-pager"} | grep -c 'Finished Dump Nextcloud' >/dev/null";
          timeout = 1200;
        }
        {
          succeed = "[ \"$(${inPod "${sysctl} show -P Result nextcloud-dump.service"})\" = success ]";
        }
      ];
    }
    {
      name = "a deleted pod stops cleanly, and its replacement has the data";
      steps = [
        {
          succeed = inPod "/run/current-system/sw/bin/sh -c 'echo kept > /var/lib/nextcloud/nixlab-test-marker'";
        }
        {
          desc = "systemd stops it on its stop signal, well within its 60s grace period (else it's killed at 60s)";
          succeed = "start=$(date +%s); ${ns} delete pod -l app.kubernetes.io/name=nextcloud --wait=true --timeout=120s; [ $(( $(date +%s) - start )) -lt 45 ]";
          timeout = 180;
        }
        {
          waitUntil = "${ns} rollout status deploy/nextcloud --timeout=10s";
          timeout = 600;
        }
        {
          waitUntil = "[ \"$(${inPod "${sysctl} is-system-running"})\" = running ]";
          timeout = 300;
        }
        {
          succeed = "${inPod "/run/current-system/sw/bin/cat /var/lib/nextcloud/nixlab-test-marker"} | grep -x kept";
        }
        {
          desc = "and it answers again";
          waitUntil = "${https} | grep -c '\"installed\":true' >/dev/null";
          timeout = 300;
        }
      ];
    }
    {
      name = "a dead service restarts the pod";
      steps = [
        { succeed = "${restarts} > /tmp/restarts-before"; }
        # (Stopped, not killed: systemd would restart it.)
        { succeed = inPod "${sysctl} stop phpfpm-nextcloud.service"; }
        {
          desc = "the liveness probe restarts the container";
          waitUntil = "[ \"$(${restarts})\" -gt \"$(cat /tmp/restarts-before)\" ]";
          timeout = 600;
        }
        {
          desc = "the restarted container booted cleanly, though /run (the pod's) kept the last boot's files";
          waitUntil = "[ \"$(${inPod "${sysctl} is-system-running"})\" = running ]";
          timeout = 600;
        }
        {
          desc = "and Nextcloud is back";
          waitUntil = "${https} | grep -c '\"installed\":true' >/dev/null";
          timeout = 600;
        }
      ];
    }
    {
      name = "a missing catalog image: the node switches by itself";
      steps = [
        {
          desc = "the node checks its pods every few minutes";
          succeed = "systemctl is-active nixlab-image-upgrade.timer";
        }
        {
          desc = "main moves on (a new commit)";
          succeed = "echo c1 > /run/test-main";
        }
        {
          desc = "Nextcloud's image goes, then its pod: the new pod can't get the image";
          succeed = "k3s ctr -n k8s.io images ls -q | grep nixlab-catalog/nextcloud | xargs k3s ctr -n k8s.io images rm && ${ns} delete pod -l app.kubernetes.io/name=nextcloud --wait=true --timeout=120s";
          timeout = 180;
        }
        {
          desc = "the pod waits for the image";
          waitUntil = "${pod} -o jsonpath='{.items[*].status.containerStatuses[*].state.waiting.reason}' | grep -E 'ErrImageNeverPull|ErrImagePull|ImagePullBackOff'";
          timeout = 300;
        }
        {
          desc = "the node's timer upgrades it to main's new commit, a switch (no boot, no reboot)";
          waitUntil = "grep -c '^switch .*rev=c1#tmaster' /run/test-rebuild.log >/dev/null";
          timeout = 600;
        }
        {
          # (Written once its upgrade has finished: while it runs, the try
          # counts as a failure, "c1 1 <time>".)
          desc = "once done, it remembers the commit, with no failures (once per commit)";
          waitUntil = "[ \"$(cat /var/lib/nixlab/image-upgrade)\" = \"c1 0 0\" ]";
          timeout = 300;
        }
        {
          desc = "it went straight to the switch";
          succeed = "! grep -q '^boot' /run/test-rebuild.log && journalctl -u nixos-upgrade | grep -c 'Targeted: a catalog image' >/dev/null";
        }
        {
          desc = "the image is back, and the pod runs again";
          waitUntil = "${ns} rollout status deploy/nextcloud --timeout=10s";
          timeout = 600;
        }
      ];
    }
  ];

  onFailure = [
    "${k} get pods -A | grep -vE 'Running|Completed'"
    "${ns} describe pod -l app.kubernetes.io/name=nextcloud | tail -40"
    "${ns} logs deploy/nextcloud --tail=60"
    (inPod "${sysctl} --failed --no-pager")
    "journalctl -u nixlab-image-upgrade -u nixos-upgrade --no-pager | tail -40"
  ];
}
