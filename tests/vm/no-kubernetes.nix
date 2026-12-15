# NixOS VM test of a lab without Kubernetes (kubernetes.enable = false): one
# machine, no k3s, a native app (a container under Podman) behind Caddy.
# Checks that k3s isn't running, that the app answers at
# https://<app>.<domain> with a certificate from Caddy's internal CA (and,
# from another machine on the LAN, only there: not on its own port), and
# that Pi-hole (natively) resolves the app's name to the gateway, and that
# the status page (Gatus, at status.<domain> through Caddy) shows the app up.
# The app has route rules (routeRules), which Caddy serves: a redirect, and
# a path prefix stripped on the way, with a request and a response header.
{
  pkgs,
  images,
  mkVmLab,
  mkVmTest,
  vmNode,
  nativeSingle,
  soloMaster,
  whoamiNative,
}:

let
  inherit (pkgs) lib;
  whoamiImage = images.vm-native-app.whoami;
  lab = mkVmLab {
    overrides = nativeSingle // {
      pihole.enable = true;
      statusPage.enable = true;
      upstreamDns = "127.0.0.2#5399";
    };
    replace.nodes.tmaster = soloMaster "192.168.1.1";
    extraAppModules = [ (whoamiNative { inherit routeRules; }) ];
  };
  routeRules = [
    {
      matches = [
        {
          path = {
            type = "PathPrefix";
            value = "/old";
          };
        }
      ];
      filters = [
        {
          type = "RequestRedirect";
          requestRedirect = {
            path = {
              type = "ReplacePrefixMatch";
              replacePrefixMatch = "/new";
            };
            statusCode = 301;
          };
        }
      ];
    }
    {
      matches = [
        {
          path = {
            type = "PathPrefix";
            value = "/api";
          };
        }
      ];
      filters = [
        {
          type = "URLRewrite";
          urlRewrite.path = {
            type = "ReplacePrefixMatch";
            replacePrefixMatch = "/";
          };
        }
        {
          type = "RequestHeaderModifier";
          requestHeaderModifier.set = [
            {
              name = "X-From";
              value = "nixlab";
            }
          ];
        }
        {
          type = "ResponseHeaderModifier";
          responseHeaderModifier.set = [
            {
              name = "X-Rule";
              value = "api";
            }
          ];
        }
      ];
    }
    # Everything else: the app, as without rules.
    { }
  ];
  host = "whoami.yourdomain.example.com";
  rootCa = "/var/lib/caddy/.local/share/caddy/pki/authorities/local/root.crt";
in
mkVmTest {
  name = "nixlab-no-kubernetes";
  inherit lab;
  node = {
    imports = [ (vmNode lab "tmaster" { cores = 2; }) ];
    virtualisation.oci-containers.containers.whoami.imageFile = whoamiImage;
    environment.systemPackages = [
      pkgs.curl
      pkgs.dig
      pkgs.jq
    ];
    # Pi-hole's upstream (the VM has no internet): answers every name, so
    # Pi-hole's gravity sees working DNS. Pi-hole checks through the
    # machine's own resolver: here, Pi-hole itself (a real lab's comes from
    # the router).
    networking.nameservers = lib.mkForce [ "127.0.0.1" ];
    networking.interfaces.lo.ipv4.addresses = [
      {
        address = "127.0.0.1";
        prefixLength = 8;
      }
      {
        address = "127.0.0.2";
        prefixLength = 8;
      }
    ];
    services.coredns = {
      enable = true;
      config = ''
        .:5399 {
          bind 127.0.0.2
          template ANY A {
            answer "{{ .Name }} 60 IN A 192.0.2.1"
          }
          template ANY AAAA {
            rcode NOERROR
          }
        }
      '';
    };
    # Pi-hole's upstream (the VM has no internet): answers every name, so
    # Pi-hole sees working DNS and loads its blocklist.
  };

  # A device on the LAN (machines are numbered by name: tmaster .1,
  # visitor .2).
  extraNodes.visitor = {
    environment.systemPackages = [ pkgs.curl ];
  };

  subtests = [
    {
      name = "no k3s; the app answers through Caddy over HTTPS";
      steps = [
        {
          waitForUnit = "multi-user.target";
          timeout = 600;
        }
        {
          desc = "no Kubernetes";
          fail = "systemctl is-active k3s";
        }
        {
          waitForUnit = "podman-whoami.service";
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
        {
          desc = "the app, at its address, with a certificate the CA vouches for";
          waitUntil = "curl -sS --max-time 10 --cacert ${rootCa} --resolve ${host}:443:127.0.0.1 https://${host}/ | grep -c '^Hostname:' >/dev/null";
          timeout = 120;
        }
      ];
    }
    {
      name = "the app's route rules, served by Caddy";
      steps = [
        {
          desc = "a redirect, the rest of the path kept, with its status";
          succeed = "[ \"$(curl -sS --max-time 10 --cacert ${rootCa} --resolve ${host}:443:127.0.0.1 -o /dev/null -w '%{http_code} %{redirect_url}' 'https://${host}/old/x?q=1')\" = '301 https://${host}/new/x?q=1' ]";
        }
        {
          desc = "a path rule: the prefix stripped, a request header set, a response header set";
          succeed = "out=$(curl -sS -i --max-time 10 --cacert ${rootCa} --resolve ${host}:443:127.0.0.1 https://${host}/api/hello | tr -d '\\r'); echo \"$out\" | grep -q '^GET /hello HTTP' && echo \"$out\" | grep -qi '^X-From: nixlab$' && echo \"$out\" | grep -qi '^X-Rule: api$'";
        }
        {
          desc = "a path that only looks like the prefix: the app, as it is";
          succeed = "curl -sS --max-time 10 --cacert ${rootCa} --resolve ${host}:443:127.0.0.1 https://${host}/apix | grep -q '^GET /apix HTTP'";
        }
      ];
    }
    {
      # Podman forwards a published port before the firewall's input rules
      # see it: nixlab's forward rule keeps it to the lab's own machines.
      name = "from the LAN: the app through Caddy, never its port directly";
      steps = [
        {
          on = "visitor";
          waitForUnit = "multi-user.target";
          timeout = 300;
        }
        {
          on = "visitor";
          desc = "HTTPS through the gateway";
          waitUntil = "curl -sSk --max-time 10 --resolve ${host}:443:192.168.1.1 https://${host}/ | grep -c '^Hostname:' >/dev/null";
          timeout = 120;
        }
        {
          on = "visitor";
          desc = "the app's own port, past the gateway, is closed to the LAN";
          fail = "curl -sS --max-time 5 http://192.168.1.1:8080/";
        }
      ];
    }
    {
      name = "Pi-hole: the app's name points at the gateway, ads are blocked";
      steps = [
        {
          waitForUnit = "pihole-ftl.service";
          timeout = 300;
        }
        {
          desc = "the app's name";
          waitUntil = "[ \"$(dig +short @127.0.0.1 ${host})\" = 192.168.1.1 ]";
          timeout = 300;
        }
        {
          waitForUnit = "nixlab-pihole-blocklist.service";
          timeout = 600;
        }
        {
          desc = "a domain on Steven Black's list is blocked";
          waitUntil = "[ \"$(dig +short @127.0.0.1 ck.getcookiestxt.com)\" = 0.0.0.0 ]";
          timeout = 300;
        }
      ];
    }
    {
      name = "the status page shows the app up";
      steps = [
        {
          waitForUnit = "gatus.service";
          timeout = 300;
        }
        {
          waitUntil = "curl -sS --max-time 10 --cacert ${rootCa} --resolve status.yourdomain.example.com:443:127.0.0.1 https://status.yourdomain.example.com/api/v1/endpoints/statuses | jq -e '.[] | select(.name == \"${host}\") | .results[-1].success == true' >/dev/null";
          timeout = 240;
        }
      ];
    }
  ];

  onFailure = [
    "systemctl status caddy podman-whoami --no-pager | tail -30; journalctl -u caddy --no-pager | tail -20; journalctl -u pihole-ftl -u nixlab-pihole-blocklist --no-pager | tail -30"
  ];
}
