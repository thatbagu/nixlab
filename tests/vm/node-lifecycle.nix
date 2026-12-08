# NixOS VM test of `nixlab promote` and `nixlab remove-node` on a real
# cluster: one master (embedded etcd, --cluster-init) and two workers. The
# tools run as you would run them, from a homelab repository (here on the
# master, which stays throughout), over SSH to the nodes; `nixlab upgrade`,
# which builds main of your repository on the node, is a stand-in that
# switches the node to its configuration built from the vars.nix the tool
# wrote (the test checks the two agree). An app (two replicas, a Service, a
# PodDisruptionBudget) is probed every second throughout. Checks that:
# - promote refuses one worker alone (two masters: an even number)
# - promote turns both workers into masters: vars.nix as expected, committed
#   and pushed; three etcd members (etcdctl, the truth), three Ready
#   control-plane nodes; the app kept answering
# - remove-node takes both new masters out again, one at a time: etcd's
#   members go 3, 2, 1 (never losing quorum), the API keeps answering, the
#   app keeps answering (a short blip allowed, no sustained outage); the
#   nodes are gone from the cluster, k3s stopped on them, vars.nix and
#   hosts/ without them, committed and pushed
# - remove-node refuses the last master
{
  pkgs,
  lib,
  allLayersOff,
  baseVars,
  mkVmLab,
  mkTools,
  testLib,
  vmNode,
}:

let
  images = import ./images.nix { inherit pkgs; };
  inherit (images.vm-multinode) whoami;
  k = "k3s kubectl";

  # The test network numbers the machines in name order: tmaster .1,
  # tworker1 .2, tworker2 .3.
  node = name: n: master: {
    hostname = name;
    inherit master;
    disk = "/dev/vda";
    tags = [
      "homelab"
      (if master then "master" else "worker")
    ];
    address = "192.168.1.${toString n}";
  };
  # The lab before, after promote (what promote writes: master = true on the
  # workers, clusterInit on the master the cluster grew from), and after
  # remove-node.
  nodes = {
    before = {
      tmaster = node "tmaster" 1 true;
      tworker1 = node "tworker1" 2 false;
      tworker2 = node "tworker2" 3 false;
    };
    promoted = {
      tmaster = node "tmaster" 1 true // {
        clusterInit = true;
      };
      tworker1 = node "tworker1" 2 true;
      tworker2 = node "tworker2" 3 true;
    };
    removed = {
      inherit (nodes.promoted) tmaster;
    };
  };
  labs = lib.mapAttrs (
    _: n:
    mkVmLab {
      overrides = allLayersOff;
      replace.nodes = n;
    }
  ) nodes;
  toolsOf =
    n:
    mkTools {
      vars = lib.recursiveUpdate baseVars allLayersOff // {
        nodes = n;
      };
    };
  # Each tool built from the vars.nix it runs on (nixlab runs from your
  # repository as it is).
  inherit (toolsOf nodes.before) promote;
  remove = (toolsOf nodes.promoted).remove-node;
  removeLast = (toolsOf nodes.removed).remove-node;

  # The repository's vars.nix, written the way a person would.
  varsFile = pkgs.writeText "vars.nix" ''
    {
      username = "ci";
      nodes = {
        tmaster = {
          hostname = "tmaster";
          master = true;
          disk = "/dev/vda";
          tags = [ "homelab" "master" ];
          address = "192.168.1.1";
        };
        tworker1 = {
          hostname = "tworker1";
          master = false;
          disk = "/dev/vda";
          tags = [ "homelab" "worker" ];
          address = "192.168.1.2";
        };
        tworker2 = {
          hostname = "tworker2";
          master = false;
          disk = "/dev/vda";
          tags = [ "homelab" "worker" ];
          address = "192.168.1.3";
        };
      };
    }
  '';
  # vars.nix's nodes are these (JSON, keys sorted).
  varsNodesAre =
    n:
    "[ \"$(cd /root/lab && nix-instantiate --eval --strict --json -E '(import ./vars.nix).nodes' | jq -Sc .)\" = ${lib.escapeShellArg (builtins.toJSON n)} ]";

  # `nixlab upgrade <node>`'s stand-in: the node switches to its
  # configuration with the promoted vars.nix (the VMs can't fetch the
  # repository's flake inputs).
  upgrade = pkgs.writeShellScript "nixlab-test-upgrade" ''
    set -euo pipefail
    echo "==> (test) nixlab upgrade $1: switching it to the promoted configuration"
    ssh -o BatchMode=yes ci@"$1" 'sudo sh -c "s=\$(readlink -f /etc/nixlab-test-promoted) && \$s/bin/switch-to-configuration test"'
  '';

  # etcd's members, as etcd says: "<name> <isLearner>" per member.
  etcdMembers = pkgs.writeShellScriptBin "etcd-members" ''
    set -euo pipefail
    d=/var/lib/rancher/k3s/server/tls/etcd
    ${pkgs.etcd}/bin/etcdctl --command-timeout=5s --endpoints=https://127.0.0.1:2379 \
      --cacert=$d/server-ca.crt --cert=$d/client.crt --key=$d/client.key member list -w simple \
      | ${pkgs.gawk}/bin/awk -F', ' '{ print $3, $6 }' | sort
  '';
  # etcd has exactly these voting members (k3s names them <hostname>-<id>).
  membersAre =
    hosts:
    "m=$(etcd-members) && echo \"$m\" >&2 && [ \"$(echo \"$m\" | sed -E 's/-[0-9a-f]+ false$//' | tr '\\n' ' ')\" = ${
      lib.escapeShellArg (lib.concatMapStrings (h: h + " ") hosts)
    } ]";

  # Every second: whether the app answers through its Service, whether the
  # API does, and how many members etcd has, into /run/probe.log. (It runs
  # under systemd-run, whose PATH has no coreutils: its own PATH.)
  probe = pkgs.writeShellScript "nixlab-test-probe" ''
    export PATH=${
      lib.makeBinPath [
        pkgs.coreutils
        pkgs.curl
        pkgs.gawk
      ]
    }:$PATH
    k() { timeout 4 /run/current-system/sw/bin/k3s kubectl "$@"; }
    ip=$(k get svc web -o jsonpath='{.spec.clusterIP}')
    while :; do
      web=down; ${pkgs.curl}/bin/curl -sf -m 2 -o /dev/null "http://$ip/" && web=up
      api=down; k get --raw /readyz >/dev/null 2>&1 && api=up
      n=$(${etcdMembers}/bin/etcd-members 2>/dev/null | wc -l) || n="?"
      echo "$(date +%s) web=$web api=$api etcd=$n" >> /run/probe.log
      sleep 1
    done
  '';
  # probe-since <file with an epoch>: the longest runs of the app and the
  # API down since then, and etcd's member counts as they changed. Fails on
  # a line that isn't the probe's, or on none since then (a broken probe).
  probeSince = pkgs.writeShellScriptBin "probe-since" ''
    ${pkgs.gawk}/bin/awk -v since="$(cat "$1")" '
      !/^[0-9]+ web=(up|down) api=(up|down) etcd=/ { bad++; next }
      $1 < since { next }
      { n++ }
      { split($2, w, "="); split($3, a, "="); split($4, e, "=")
        wd = w[2] == "down" ? wd + 1 : 0; if (wd > wmax) wmax = wd
        ad = a[2] == "down" ? ad + 1 : 0; if (ad > amax) amax = ad
        if (e[2] ~ /^[1-9][0-9]*$/ && e[2] != last) { seq = seq (seq == "" ? "" : " ") e[2]; last = e[2] } }
      END {
        if (bad || !n) { printf "probe.log: %d malformed lines, %d since the mark\n", bad, n; exit 1 }
        printf "web-down=%d api-down=%d etcd=%s\n", wmax, amax, seq
      }
    ' /run/probe.log
  '';
  # The probe's verdict since <mark>: etcd's counts went <seq> (unless
  # null), the app and (unless null) the API never down longer than that
  # many seconds.
  probeOk =
    mark: seq: webMax: apiMax:
    "r=$(probe-since /run/mark-${mark}) && echo \"$r\" >&2 && "
    + "[[ \"$r\" =~ ^web-down=([0-9]+)\\ api-down=([0-9]+)\\ etcd=(.*)$ ]] && "
    + lib.optionalString (seq != null) "[ \"\${BASH_REMATCH[3]}\" = ${lib.escapeShellArg seq} ] && "
    + "[ \"\${BASH_REMATCH[1]}\" -le ${toString webMax} ]"
    + lib.optionalString (apiMax != null) " && [ \"\${BASH_REMATCH[2]}\" -le ${toString apiMax} ]";

  # The app: two replicas spread over the nodes, at least one up during
  # drains (evictions respect it).
  app = pkgs.writeText "web.yaml" (
    builtins.toJSON {
      apiVersion = "v1";
      kind = "List";
      items = [
        {
          apiVersion = "apps/v1";
          kind = "Deployment";
          metadata.name = "web";
          spec = {
            replicas = 2;
            selector.matchLabels.app = "web";
            template = {
              metadata.labels.app = "web";
              spec = {
                containers = [
                  {
                    name = "web";
                    image = whoami.ref;
                    imagePullPolicy = "IfNotPresent";
                    ports = [ { containerPort = 80; } ];
                    readinessProbe.httpGet = {
                      path = "/";
                      port = 80;
                    };
                  }
                ];
                topologySpreadConstraints = [
                  {
                    maxSkew = 1;
                    topologyKey = "kubernetes.io/hostname";
                    whenUnsatisfiable = "ScheduleAnyway";
                    labelSelector.matchLabels.app = "web";
                  }
                ];
              };
            };
          };
        }
        {
          apiVersion = "v1";
          kind = "Service";
          metadata.name = "web";
          spec = {
            selector.app = "web";
            ports = [ { port = 80; } ];
          };
        }
        {
          apiVersion = "policy/v1";
          kind = "PodDisruptionBudget";
          metadata.name = "web";
          spec = {
            minAvailable = 1;
            selector.matchLabels.app = "web";
          };
        }
      ];
    }
  );

  # Each machine: its node configuration in the lab before; the same machine
  # with the promoted lab's settings is /etc/nixlab-test-promoted (what the
  # upgrade stand-in switches to).
  machine =
    name:
    { config, extendModules, ... }:
    {
      imports = [
        (vmNode labs.before name {
          memory = 2560;
          cores = 2;
          diskSize = 4096;
          persist = 6144;
          images = [ whoami ];
        })
      ];
      options.nixlabTest.promoted = lib.mkOption {
        type = lib.types.bool;
        default = false;
      };
      config = {
        _module.args = lib.mapAttrs (_: lib.mkDefault) (labs.before.specialArgsFor name);
        system.switch.enable = true;
        # The workstation's key (the tools run as you, over SSH).
        users.users.ci.openssh.authorizedKeys.keyFiles = [ ./install-test-key.pub ];
        environment.etc."nixlab-test-promoted" = lib.mkIf (!config.nixlabTest.promoted) {
          source =
            (extendModules {
              modules = [
                {
                  nixlabTest.promoted = true;
                  _module.args = lib.mapAttrs (_: lib.mkForce) (labs.promoted.specialArgsFor name);
                }
              ];
            }).config.system.build.toplevel;
        };
      };
    };

  # The tools' output, each line with the time (to read against the probe's).
  run =
    log: cmd:
    "cd /root/lab && ${cmd} 2>&1 | gawk '{ print strftime(\"%s\"), $0; fflush() }' | tee /run/${log}.log >&2";
  env = "NIXLAB_UPGRADE=${upgrade} NIXLAB_POLL=3";
  readyMasters =
    n:
    "[ \"$(${k} get nodes -l node-role.kubernetes.io/control-plane=true --no-headers | grep -cw Ready)\" = ${toString n} ]";
  appServes = "${k} rollout status deploy/web --timeout=10s && curl -sf -m 5 http://$(${k} get svc web -o jsonpath='{.spec.clusterIP}')/ | grep -c 'Hostname: web' >/dev/null";
  pushed = "[ \"$(git -C /root/lab rev-parse HEAD)\" = \"$(git -C /root/remote.git rev-parse main)\" ] && git -C /root/lab diff --quiet HEAD";
in
testLib.mkVmTest {
  name = "nixlab-node-lifecycle";
  nodeName = "tmaster";
  node = {
    imports = [ (machine "tmaster") ];
    environment.systemPackages = [
      pkgs.git
      pkgs.jq
      pkgs.curl
      pkgs.gawk
      etcdMembers
      probeSince
    ];
  };
  extraNodes = {
    tworker1 = machine "tworker1";
    tworker2 = machine "tworker2";
  };

  subtests = [
    {
      name = "a master and two workers; the app runs";
      steps = [
        { waitForUnit = "k3s.service"; }
        {
          on = "tworker1";
          waitForUnit = "k3s.service";
        }
        {
          on = "tworker2";
          waitForUnit = "k3s.service";
        }
        {
          desc = "three Ready nodes, one of them in the control plane";
          waitUntil = "[ \"$(${k} get nodes --no-headers | grep -cw Ready)\" = 3 ] && ${readyMasters 1}";
          timeout = 900;
        }
        {
          desc = "embedded etcd, one member: the master";
          waitUntil = membersAre [ "tmaster" ];
          timeout = 120;
        }
        {
          waitUntil = "${k} -n default get serviceaccount default";
          timeout = 300;
        }
        { succeed = "${k} apply -f ${app}"; }
        {
          desc = "the app answers through its Service";
          waitUntil = appServes;
          timeout = 600;
        }
        {
          desc = "probed every second from now on";
          succeed = "date +%s > /run/mark-start && systemd-run --unit=nixlab-test-probe ${probe}";
        }
        {
          desc = "the repository: vars.nix and the workers' hardware configs, pushed to its remote's main; SSH to the nodes as you";
          succeed = ''
            install -D -m 0600 ${./install-test-key} /root/.ssh/test-key
            printf 'Host *\n  IdentityFile /root/.ssh/test-key\n  StrictHostKeyChecking no\n  UserKnownHostsFile /dev/null\n  LogLevel ERROR\n' > /root/.ssh/config
            git init -q --bare -b main /root/remote.git
            mkdir /root/lab && cd /root/lab && git init -q -b main
            touch flake.nix && cp ${varsFile} vars.nix && chmod u+w vars.nix
            for h in tmaster tworker1 tworker2; do mkdir -p hosts/$h && echo '{ }' > hosts/$h/hardware-configuration.nix; done
            git add -A && git -c user.name=t -c user.email=t@t commit -qm lab
            git remote add origin /root/remote.git && git push -q -u origin main
            for a in 192.168.1.1 192.168.1.2 192.168.1.3; do ssh -o BatchMode=yes ci@$a true; done
          '';
        }
        {
          desc = "the stand-in's view of the lab is the tools': vars.nix's nodes are the lab's";
          succeed = varsNodesAre nodes.before;
        }
      ];
    }
    {
      name = "promote refuses one worker alone";
      steps = [
        {
          desc = "two masters would be an even number: refused, nothing changed";
          succeed = ''
            out=$(cd /root/lab && ${env} ${promote}/bin/nixlab-promote tworker1 --yes 2>&1) && { echo "promote accepted one worker: $out" >&2; exit 1; }
            echo "$out" >&2
            echo "$out" | grep -c 'even number' >/dev/null
            ${pushed} && [ "$(git -C /root/lab rev-list --count HEAD)" = 1 ]
            ${readyMasters 1}
          '';
        }
      ];
    }
    {
      name = "promote makes both workers masters";
      steps = [
        { succeed = "date +%s > /run/mark-promote"; }
        {
          succeed = run "promote" "${env} ${promote}/bin/nixlab-promote tworker1 tworker2 --yes";
          timeout = 2400;
        }
        {
          desc = "vars.nix: both master = true, clusterInit on tmaster; committed and pushed";
          succeed = "${varsNodesAre nodes.promoted} && ${pushed} && git -C /root/lab log -1 --format=%s | grep -c 'promote' >/dev/null";
        }
        {
          desc = "etcd has three voting members";
          waitUntil = membersAre [
            "tmaster"
            "tworker1"
            "tworker2"
          ];
          timeout = 300;
        }
        {
          desc = "three Ready control-plane nodes, each an etcd member";
          succeed = "${readyMasters 3} && [ \"$(${k} get nodes -l node-role.kubernetes.io/etcd=true --no-headers | grep -cw Ready)\" = 3 ]";
        }
        {
          on = "tworker2";
          desc = "the new masters run k3s' server";
          succeed = "systemctl cat k3s | grep -c 'k3s server' >/dev/null && [ -d /var/lib/rancher/k3s/server/db/etcd ]";
        }
        {
          desc = "the app answers, and kept answering";
          succeed = "${appServes} && ${probeOk "promote" null 15 null}";
        }
      ];
    }
    {
      name = "remove-node takes two masters out, one at a time";
      steps = [
        {
          desc = "the app spread again over the three nodes (a replica on a node that leaves: its drain is exercised)";
          succeed = "${k} get pods -l app=web -o wide >&2; ${k} rollout restart deploy/web && ${k} rollout status deploy/web --timeout=300s && ${k} get pods -l app=web -o wide >&2";
          timeout = 400;
        }
        { succeed = "date +%s > /run/mark-remove"; }
        {
          succeed = run "remove" "${remove}/bin/nixlab-remove-node tworker1 tworker2 --yes";
          timeout = 2400;
        }
        {
          desc = "etcd went 3, 2, 1 members; the API never down long, nor the app";
          succeed = probeOk "remove" "3 2 1" 15 30;
        }
        {
          desc = "etcd has one member: tmaster";
          succeed = membersAre [ "tmaster" ];
        }
        {
          desc = "the API answers; only tmaster is in the cluster";
          succeed = "${k} get --raw /readyz && [ \"$(${k} get nodes -o name)\" = node/tmaster ]";
        }
        {
          desc = "the app answers, both replicas on tmaster";
          waitUntil = "${appServes} && [ \"$(${k} get deploy web -o jsonpath='{.status.readyReplicas}')\" = 2 ]";
          timeout = 300;
        }
        {
          on = "tworker1";
          desc = "k3s stopped on the removed nodes";
          fail = "systemctl is-active k3s.service";
        }
        {
          on = "tworker2";
          fail = "systemctl is-active k3s.service";
        }
        {
          desc = "vars.nix and hosts/ without them; committed and pushed";
          succeed = "${varsNodesAre nodes.removed} && [ ! -e /root/lab/hosts/tworker1 ] && [ ! -e /root/lab/hosts/tworker2 ] && [ -e /root/lab/hosts/tmaster ] && ${pushed}";
        }
        {
          desc = "(the log: did k3s remove the etcd members itself, on kubectl delete node?)";
          succeed = "journalctl -u k3s --no-pager --since=@$(cat /run/mark-remove) | grep -iE 'member' | tail -20 >&2 || true";
        }
      ];
    }
    {
      name = "remove-node refuses the last master";
      steps = [
        {
          succeed = ''
            out=$(cd /root/lab && ${removeLast}/bin/nixlab-remove-node tmaster --yes 2>&1) && { echo "remove-node accepted the last master: $out" >&2; exit 1; }
            echo "$out" >&2
            echo "$out" | grep -c 'last master' >/dev/null
            ${pushed}
            ${varsNodesAre nodes.removed}
            systemctl is-active k3s.service
            ${k} get --raw /readyz
          '';
        }
      ];
    }
  ];

  onFailure = [
    "cat /run/promote.log /run/remove.log 2>/dev/null | tail -80"
    "tail -60 /run/probe.log"
    "${k} get nodes -o wide; ${k} get pods -A -o wide"
    "etcd-members"
    "journalctl -u k3s --no-pager | grep -iE 'etcd|member|error' | tail -40"
    {
      on = "tworker1";
      cmd = "systemctl status k3s --no-pager | head -20; journalctl -u k3s --no-pager | tail -40";
    }
    {
      on = "tworker2";
      cmd = "systemctl status k3s --no-pager | head -20; journalctl -u k3s --no-pager | tail -40";
    }
  ];
}
