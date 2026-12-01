# NixOS VM test of a lab without Kubernetes on two machines
# (kubernetes.enable = false, profile "cluster"): an app on each (containers
# under Podman), Caddy on the master in front of both, Prometheus on the
# master. Checks that:
# - neither machine runs k3s
# - from a device on the LAN, both apps answer through the master's gateway
#   over HTTPS, and the worker's app is never reachable on its own port
# - Pi-hole runs on the worker (pihole.node), not on the gateway's node: from
#   the master and the LAN, names resolve there, to the gateway (the master),
#   which serves the app found that way
# - the master monitors both machines, and the status page shows both apps up
# - when the worker goes down, the master's app keeps working, the worker's
#   app fails at the gateway (no failover without Kubernetes), and
#   monitoring sees the worker down
{
  pkgs,
  mkVmLab,
  testLib,
  vmNode,
}:

let
  inherit (pkgs) lib;
  whoamiImage = (import ./images.nix { inherit pkgs; }).vm-native-app.whoami;
  lab = mkVmLab {
    overrides = {
      kubernetes.enable = false;
      # Certificates from Caddy's internal CA (the VMs are offline).
      cloudflare.enable = false;
      # Pi-hole on the worker, away from the gateway (pihole.node).
      pihole = {
        enable = true;
        node = "tworker";
      };
      monitoring.enable = true;
      statusPage.enable = true;
      # Machines are numbered by name: tmaster .1, tworker .2, visitor .3.
      nodes = {
        tmaster.address = "192.168.1.1";
        tworker.address = "192.168.1.2";
      };
    };
    extraAppModules = [
      (
        { nixlab, ... }:
        {
          imports = [
            # (whoami listens on 80 unless told.)
            (nixlab.app {
              name = "whoami";
              port = 8080;
              image = whoamiImage.ref;
              runtime = "native";
              node = "tmaster";
              env.WHOAMI_PORT_NUMBER = 8080;
            })
            (nixlab.app {
              name = "echo";
              port = 8081;
              image = whoamiImage.ref;
              runtime = "native";
              node = "tworker";
              env.WHOAMI_PORT_NUMBER = 8081;
            })
          ];
        }
      )
    ];
  };
  domain = "yourdomain.example.com";
  rootCa = "/var/lib/caddy/.local/share/caddy/pki/authorities/local/root.crt";
  machine = name: {
    imports = [
      (vmNode lab name {
        cores = 2;
        persist = 1024;
      })
    ];
    _module.args = lib.mapAttrs (_: lib.mkDefault) (lab.specialArgsFor name);
    virtualisation.oci-containers.containers =
      if name == "tmaster" then
        { whoami.imageFile = whoamiImage; }
      else
        { echo.imageFile = whoamiImage; };
    environment.systemPackages = [
      pkgs.curl
      pkgs.jq
      pkgs.dig
    ];
  };
  # Through the master's gateway, from wherever it runs.
  https =
    app: "curl -sSk --max-time 10 --resolve ${app}.${domain}:443:192.168.1.1 https://${app}.${domain}/";
  promUp =
    instance: value:
    "curl -s --max-time 10 'http://127.0.0.1:9090/api/v1/query?query=up%7Bjob%3D%22node%22%2Cinstance%3D%22${instance}%22%7D' | jq -e '.data.result[0].value[1] == \"${value}\"' >/dev/null";
in
testLib.mkVmTest {
  name = "nixlab-no-kubernetes-multi";
  nodeName = "tmaster";
  node = machine "tmaster";
  extraNodes = {
    tworker = machine "tworker";
    visitor = {
      environment.systemPackages = [
        pkgs.curl
        pkgs.dig
      ];
    };
  };

  subtests = [
    {
      name = "two machines, no k3s, an app on each";
      steps = [
        {
          waitForUnit = "multi-user.target";
          timeout = 600;
        }
        {
          on = "tworker";
          waitForUnit = "multi-user.target";
          timeout = 600;
        }
        {
          desc = "no Kubernetes on the master";
          fail = "systemctl is-active k3s";
        }
        {
          on = "tworker";
          desc = "nor on the worker";
          fail = "systemctl is-active k3s";
        }
        {
          waitForUnit = "podman-whoami.service";
          timeout = 300;
        }
        {
          on = "tworker";
          waitForUnit = "podman-echo.service";
          timeout = 300;
        }
        {
          waitForUnit = "caddy.service";
          timeout = 300;
        }
        {
          desc = "Caddy made its internal CA";
          waitUntil = "test -s ${rootCa}";
          timeout = 120;
        }
      ];
    }
    {
      name = "from the LAN: both apps through the master's gateway, the worker's port closed";
      steps = [
        {
          on = "visitor";
          waitForUnit = "multi-user.target";
          timeout = 300;
        }
        {
          on = "visitor";
          desc = "the master's app";
          waitUntil = "${https "whoami"} | grep -c '^Hostname:' >/dev/null";
          timeout = 120;
        }
        {
          on = "visitor";
          desc = "the worker's app, through the master";
          waitUntil = "${https "echo"} | grep -c '^Hostname:' >/dev/null";
          timeout = 120;
        }
        {
          desc = "the master reaches the worker's app on its port (the gateway's path)";
          succeed = "curl -sS --max-time 5 http://192.168.1.2:8081/ | grep -c '^Hostname:' >/dev/null";
        }
        {
          on = "visitor";
          desc = "the LAN doesn't: the worker's app only through the gateway";
          fail = "curl -sS --max-time 5 http://192.168.1.2:8081/";
        }
        {
          on = "visitor";
          desc = "nor the worker's node-exporter";
          fail = "curl -sS --max-time 5 http://192.168.1.2:9100/metrics";
        }
      ];
    }
    {
      name = "Pi-hole on the worker: names resolve there, to the gateway on the master";
      steps = [
        {
          on = "tworker";
          waitForUnit = "pihole-ftl.service";
          timeout = 300;
        }
        {
          desc = "the master asks the worker's Pi-hole: the app's name is the gateway's (the master's) address";
          waitUntil = "[ \"$(dig +short +time=2 +tries=1 @192.168.1.2 echo.${domain})\" = 192.168.1.1 ]";
          timeout = 300;
        }
        {
          desc = "the master runs no Pi-hole";
          fail = "systemctl is-active pihole-ftl";
        }
        {
          desc = "nor answers DNS";
          succeed = "[ \"$(dig +short +time=2 +tries=1 @192.168.1.1 echo.${domain} || true)\" != 192.168.1.1 ]";
        }
        {
          on = "visitor";
          desc = "from the LAN: the name from Pi-hole, the app through the gateway there";
          succeed = "ip=$(dig +short +time=2 +tries=1 @192.168.1.2 echo.${domain}); [ \"$ip\" = 192.168.1.1 ]; curl -sSk --max-time 10 --resolve echo.${domain}:443:$ip https://echo.${domain}/ | grep -c '^Hostname:' >/dev/null";
        }
      ];
    }
    {
      name = "the master monitors both machines; the status page shows both apps";
      steps = [
        {
          waitForUnit = "prometheus.service";
          timeout = 300;
        }
        {
          desc = "the master's node-exporter is up";
          waitUntil = promUp "127.0.0.1:9100" "1";
          timeout = 180;
        }
        {
          desc = "the worker's too";
          waitUntil = promUp "192.168.1.2:9100" "1";
          timeout = 180;
        }
        {
          waitForUnit = "gatus.service";
          timeout = 300;
        }
        {
          desc = "both apps up on the status page";
          waitUntil = "curl -sS --max-time 10 --cacert ${rootCa} --resolve status.${domain}:443:127.0.0.1 https://status.${domain}/api/v1/endpoints/statuses | jq -e '[.[] | select(.name == \"whoami.${domain}\" or .name == \"echo.${domain}\") | .results[-1].success] == [true, true]' >/dev/null";
          timeout = 240;
        }
      ];
    }
    {
      # Without Kubernetes nothing moves an app: the worker's is down until
      # it's back (or moved), the rest of the lab carries on.
      name = "the worker goes down: the master's app carries on, monitoring sees it";
      steps = [
        {
          on = "tworker";
          shutdown = true;
        }
        {
          desc = "the master's app still answers";
          succeed = "${https "whoami"} | grep -c '^Hostname:' >/dev/null";
        }
        {
          desc = "the worker's app fails at the gateway";
          waitUntil = "! (${https "echo"} | grep -c '^Hostname:' >/dev/null)";
          timeout = 60;
        }
        {
          desc = "Prometheus sees the worker down";
          waitUntil = promUp "192.168.1.2:9100" "0";
          timeout = 180;
        }
      ];
    }
  ];

  onFailure = [
    "systemctl status caddy podman-whoami prometheus --no-pager | tail -30; journalctl -u caddy --no-pager | tail -20"
    {
      on = "tworker";
      cmd = "systemctl status pihole-ftl --no-pager | tail -20; journalctl -u pihole-ftl --no-pager | tail -30";
    }
  ];
}
