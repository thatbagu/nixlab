# NixOS VM test of Technitium DNS Server as the lab's DNS on Kubernetes
# (dns.provider = "technitium", on profile = "single": every service at
# the node's address) and a client on the LAN, which is also the upstream
# (upstreamDns, the router's address in a real lab: a stand-in here, the VM
# has no internet). Checks that:
# - Technitium runs (its Deployment), and neither Pi-hole, Blocky nor
#   AdGuard
# - from the LAN at the DNS address, it resolves the app's name to the
#   gateway (its own Primary zone, from the render, no ExternalDNS) and
#   the app answers there over HTTPS
# - it forwards every other name to the upstream
# - it blocks a listed domain (its real lists are a download the VM can't
#   make: a local file in its config dir, added through its own API, the
#   way a user would, never by hand-editing its settings)
{
  pkgs,
  images,
  k,
  mkVmLab,
  mkVmTest,
  vmNode,
  variants,
}:

let
  lab = mkVmLab variants.single-technitium-vm;
  inherit (lab.vars._nixlab) derived;
  # The DNS address (piholeIp: on one machine, the node's).
  server = derived.ipPools.pihole;
  gateway = derived.ipPools.nginxExternal;
  host = "whoami.${derived.domain}";
  dig = name: "dig +short +time=2 +tries=1 @${server} ${name} A";
  # Technitium's namespace, objects and app (named after it).
  inherit (lab.vars.dns) provider;
  ns = "${k} -n ${derived.namespaces.technitium}";
  # The stand-in upstream on the client (upstreamDns): every name at one
  # documentation address.
  upstreamAnswer = "192.0.2.1";
  # A domain only the test's own list has, and where it keeps the file
  # that lists it (Technitium's own config dir: the same volume its main
  # container mounts at /etc/dns).
  blocked = "blocked.example.org";
  listFile = "/etc/dns/nixlab-test-blocklist.txt";
in
mkVmTest {
  name = "nixlab-dns-technitium";
  inherit lab;

  node = {
    imports = [
      (vmNode lab "tmaster" {
        memory = 4096;
        cores = 4;
        diskSize = 8192;
        persist = 8192;
        images = builtins.attrValues images.vm-dns-technitium;
      })
    ];
    # Preloaded images keep only their tag (no internet to resolve digests).
    modules.k8s.stripImageDigests = true;
    environment.systemPackages = [
      pkgs.curl
      pkgs.jq
    ];
  };

  # The client (.1), and the lab's upstream DNS server: answers every name
  # with a documentation address.
  extraNodes.client = {
    environment.systemPackages = [
      pkgs.curl
      pkgs.dig
    ];
    networking.firewall.allowedUDPPorts = [ 53 ];
    networking.firewall.allowedTCPPorts = [ 53 ];
    services.coredns = {
      enable = true;
      config = ''
        .:53 {
          template ANY A {
            answer "{{ .Name }} 60 IN A ${upstreamAnswer}"
          }
          template ANY AAAA {
            rcode NOERROR
          }
        }
      '';
    };
  };

  subtests = [
    {
      name = "k3s deploys Technitium DNS Server, not Pi-hole, Blocky or AdGuard";
      steps = [
        { waitForUnit = "k3s.service"; }
        {
          desc = "Technitium's Deployment is ready";
          waitUntil = "${ns} rollout status deployment/${provider} --timeout=10s";
          timeout = 900;
        }
        {
          waitUntil = "${k} -n whoami rollout status deploy/whoami --timeout=10s";
          timeout = 900;
        }
        {
          desc = "no Pi-hole, no Blocky, no AdGuard, no ExternalDNS (Cloudflare is off)";
          succeed = "! ${k} get namespace ${derived.namespaces.pihole} && [ -z \"$(${k} -n ${derived.namespaces.dns} get daemonsets,deployments -o name | grep -E 'blocky|externaldns')\" ] && ! ${k} get namespace ${derived.namespaces.adguard}";
        }
      ];
    }
    {
      name = "from the LAN, at the DNS address";
      steps = [
        {
          on = "client";
          desc = "the app's name, at the gateway (the node)";
          waitUntil = "[ \"$(${dig host})\" = ${gateway} ]";
          timeout = 600;
        }
        {
          on = "client";
          desc = "the app answers there over HTTPS, through the gateway";
          waitUntil = "curl -fsk --max-time 10 --resolve ${host}:443:${gateway} https://${host}/ | grep -c Hostname >/dev/null";
          timeout = 600;
        }
        {
          on = "client";
          desc = "any other name, from the upstream";
          waitUntil = "[ \"$(${dig "upstream-only.example.org"})\" = ${upstreamAnswer} ]";
          timeout = 300;
        }
      ];
    }
    {
      name = "a listed domain is blocked";
      steps = [
        {
          desc = "a local list of one domain, in its mounted config dir (no download)";
          succeed = ''
            pod=$(${ns} get pod -l app.kubernetes.io/name=${provider} -o jsonpath='{.items[0].metadata.name}')
            ${ns} exec "$pod" -- sh -c 'echo "0.0.0.0 ${blocked}" > ${listFile}'
          '';
        }
        {
          desc = "added through its own admin API (admin's Secret), not its settings";
          succeed = ''
            pass=$(${ns} get secret technitium-admin -o jsonpath='{.data.password}' | base64 -d)
            ip=$(${ns} get svc technitium-http -o jsonpath='{.spec.clusterIP}')
            port=$(${ns} get svc technitium-http -o jsonpath='{.spec.ports[0].port}')
            base="http://$ip:$port"
            token=$(curl -fsS --data-urlencode "user=admin" --data-urlencode "pass=$pass" --data-urlencode includeInfo=false "$base/api/user/login" | jq -r .token)
            current=$(curl -fsS -H "Authorization: Bearer $token" --data-urlencode "token=$token" "$base/api/settings/get" | jq -r '.response.blockListUrls | join(",")')
            curl -fsS -H "Authorization: Bearer $token" --data-urlencode "token=$token" --data-urlencode "blockListUrls=$current,file://${listFile}" "$base/api/settings/set" >/dev/null
            curl -fsS -H "Authorization: Bearer $token" --data-urlencode "token=$token" "$base/api/settings/forceUpdateBlockLists" >/dev/null
          '';
        }
        {
          on = "client";
          desc = "it answers 0.0.0.0 for it";
          waitUntil = "[ \"$(${dig blocked})\" = 0.0.0.0 ]";
          timeout = 300;
        }
        {
          on = "client";
          desc = "and still resolves the app's name";
          succeed = "[ \"$(${dig host})\" = ${gateway} ]";
        }
      ];
    }
  ];

  onFailure = [
    "${k} get pods -A; ${k} get svc -A | grep LoadBalancer"
    "${ns} describe deploy,pod -l app.kubernetes.io/name=${provider}"
    "${ns} get events --sort-by=.lastTimestamp"
    "${ns} logs deployment/${provider} -c ${provider} --tail=60"
    # The apply sidecar's own log (round 9: it loops itself instead of
    # exiting on a failed attempt, modules/core/dns/providers/technitium/
    # kubernetes.nix applyLoop, so every attempt is in here, not behind
    # `--previous`);
    # kept anyway in case it did restart (an OOM, a node reboot).
    "${ns} logs deployment/${provider} -c apply --tail=60"
    "${ns} logs deployment/${provider} -c apply --tail=60 --previous"
    {
      on = "client";
      cmd = "dig @${server} ${host}";
    }
  ];
}
