# NixOS VM test of Blocky as the lab's DNS on Kubernetes
# (dns.provider = "blocky", on profile = "single": every service at the
# node's address) and a client on the LAN, which is also the upstream
# (upstreamDns, the router's address in a real lab: a stand-in here, the VM
# has no internet). Checks that:
# - Blocky runs (its DaemonSet), and neither Pi-hole nor its ExternalDNS
# - from the LAN at the DNS address, it resolves the app's name to the
#   gateway (a record from the render, no ExternalDNS), and the app answers
#   there over HTTPS
# - it forwards every other name to the upstream
# - it blocks a listed domain (Steven Black's list is a download the VM
#   can't make: a list added to its ConfigMap stands in for it)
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
  lab = mkVmLab variants.single-blocky-vm;
  inherit (lab.vars._nixlab) derived;
  # The DNS address (piholeIp: on one machine, the node's) and the
  # gateway's.
  server = derived.ipPools.pihole;
  gateway = derived.ipPools.nginxExternal;
  host = "whoami.${derived.domain}";
  dig = name: "dig +short +time=2 +tries=1 @${server} ${name} A";
  # Blocky's namespace, objects and app (named after it).
  inherit (lab.vars.dns) provider;
  ns = "${k} -n ${derived.namespaces.dns}";
  # The stand-in upstream on the client (upstreamDns): every name at one
  # documentation address.
  upstreamAnswer = "192.0.2.1";
  # A domain only the test's own list has.
  blocked = "blocked.example.org";
in
mkVmTest {
  name = "nixlab-dns-blocky";
  inherit lab;

  node = {
    imports = [
      (vmNode lab "tmaster" {
        memory = 4096;
        cores = 4;
        diskSize = 8192;
        persist = 8192;
        images = builtins.attrValues images.vm-dns-blocky;
      })
    ];
    # Preloaded images keep only their tag (no internet to resolve digests).
    modules.k8s.stripImageDigests = true;
    environment.systemPackages = [ pkgs.jq ];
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
      name = "k3s deploys Blocky, not Pi-hole";
      steps = [
        { waitForUnit = "k3s.service"; }
        {
          desc = "Blocky's DaemonSet is ready";
          waitUntil = "${ns} rollout status daemonset/${provider} --timeout=10s";
          timeout = 900;
        }
        {
          waitUntil = "${k} -n whoami rollout status deploy/whoami --timeout=10s";
          timeout = 900;
        }
        {
          desc = "no Pi-hole, no ExternalDNS (Cloudflare is off)";
          succeed = "! ${k} get namespace ${derived.namespaces.pihole} && [ -z \"$(${ns} get deployments -o name | grep externaldns)\" ]";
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
          desc = "a list of one domain, added to its config (inline: no download)";
          succeed = ''
            ${ns} get configmap ${provider} -o json \
              | jq '.data["config.yml"] |= (fromjson | .blocking.denylists |= with_entries(.value += ["\n${blocked}\n"]) | tojson)' \
              | ${k} apply -f -
            ${ns} rollout restart daemonset/${provider}
          '';
        }
        {
          waitUntil = "${ns} rollout status daemonset/${provider} --timeout=10s";
          timeout = 600;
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
    "${ns} logs daemonset/${provider} --tail=60"
    {
      on = "client";
      cmd = "dig @${server} ${host}";
    }
  ];
}
