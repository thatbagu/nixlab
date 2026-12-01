# NixOS VM test of the gateway (Traefik on the Gateway API), with two
# machines: the real master configuration (the gateway, cert-manager with the
# internal CA, the edge proxy, a web app) and a separate client. Checks that:
# - the app's host gets an HTTPS listener with a cert-manager certificate,
#   and the app answers through it with a certificate the CA vouches for
# - plain HTTP redirects to HTTPS
# - behind the edge proxy, the app sees the client's real address: MetalLB
#   (externalTrafficPolicy Local) keeps it, HAProxy passes it to Traefik with
#   the PROXY protocol
# - apps are isolated from each other (NetworkPolicies, enforced by k3s'
#   kube-router): a pod in another app's namespace can't reach the app,
#   one in a namespace its allowFrom names can, the gateway still does
#   (and the kubelet's readiness probes, from the node, still pass)
# Everything goes through nginxIp (MetalLB, as on a real LAN).
{
  pkgs,
  mkTestLab,
  testLib,
  overrides,
  extraAppModules,
}:

let
  inherit (pkgs) lib;
  images = (import ./images.nix { inherit pkgs; }).vm-gateway;
  lab = mkTestLab {
    secretsFile = ./secrets.yaml;
    inherit overrides extraAppModules;
  };
  host = "whoami.yourdomain.example.com";
  listener = "https-whoami-yourdomain-example-com";
  k = "k3s kubectl";
  ip = "192.168.1.193"; # nginxIp: the edge proxy
  # Pods with BusyBox's nc: the preloaded HAProxy image, whatever its version.
  probeImage = import ./image-ref.nix "vm-gateway" "haproxy";
in
testLib.mkVmTest {
  name = "nixlab-gateway";
  nodeName = "tmaster";
  specialArgs = lab.specialArgsFor "tmaster";

  node = {
    imports = lab.modulesFor "tmaster";
    virtualisation = {
      memorySize = 4096;
      cores = 4;
      diskSize = 8192;
      emptyDiskImages = [ 12288 ];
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
    # MetalLB's speaker answers ARP for nginxIp and talks to its peers.
    networking.firewall.allowedTCPPorts = [ 7946 ];
    networking.firewall.allowedUDPPorts = [ 7946 ];
    services.k3s.images = [ pkgs.k3s.passthru.airgap-images ] ++ images;
    # Preloaded images keep only their tag (no internet to resolve digests).
    modules.k8s.stripImageDigests = true;
    environment.systemPackages = [ pkgs.curl ];
  };

  extraNodes.client = _: {
    environment.systemPackages = [ pkgs.curl ];
  };

  subtests = [
    {
      name = "the gateway and its certificate come up";
      steps = [
        { waitForUnit = "k3s.service"; }
        { waitUntil = "${k} get nodes | grep -w Ready"; }
        {
          waitUntil = "${k} -n gateway-system rollout status deploy/traefik --timeout=10s";
          timeout = 600;
        }
        {
          desc = "cert-manager issues the app's listener certificate";
          waitUntil = "${k} -n gateway-system wait --for=condition=Ready certificate/${listener} --timeout=10s";
          timeout = 900;
        }
        {
          waitUntil = "${k} -n gateway-system wait --for=condition=Programmed gateway/nixlab --timeout=10s";
          timeout = 300;
        }
        {
          waitUntil = "${k} -n whoami rollout status deploy/whoami --timeout=10s";
          timeout = 300;
        }
        {
          waitUntil = "${k} -n gateway-system rollout status deploy/haproxy --timeout=10s";
          timeout = 300;
        }
        {
          desc = "MetalLB gives the edge proxy nginxIp";
          waitUntil = "${k} -n gateway-system get svc haproxy -o jsonpath='{.status.loadBalancer.ingress[0].ip}' | grep -x ${ip}";
          timeout = 300;
        }
      ];
    }
    {
      name = "the app answers over HTTPS, with a trusted certificate";
      steps = [
        {
          succeed = "${k} -n gateway-system get secret ${listener} -o jsonpath='{.data.ca\\.crt}' | base64 -d > /tmp/ca.crt";
        }
        {
          desc = "verified against the internal CA";
          waitUntil = "curl -sS --max-time 10 --cacert /tmp/ca.crt --resolve ${host}:443:${ip} https://${host}/ | grep -c '^Hostname: whoami' >/dev/null";
          timeout = 300;
        }
        # (Traefik spells out the default port: https://<host>:443/.)
        {
          desc = "plain HTTP redirects to HTTPS";
          waitUntil = "r=$(curl -s --max-time 10 -o /dev/null -w '%{http_code} %{redirect_url}' --resolve ${host}:80:${ip} http://${host}/); echo \"redirect: $r\"; case \"$r\" in '301 https://${host}/'|'301 https://${host}:443/') ;; *) exit 1;; esac";
        }
      ];
    }
    {
      name = "the app sees the client's real address through the edge proxy";
      steps = [
        {
          on = "client";
          desc = "X-Forwarded-For is the client, not the edge proxy";
          waitUntil = "curl -sk --max-time 10 --resolve ${host}:443:${ip} https://${host}/ | grep -c \"^X-Forwarded-For: $(ip -4 -o addr show eth1 | awk '{print $4}' | cut -d/ -f1)\" >/dev/null";
          timeout = 120;
        }
      ];
    }
    {
      # The gateway trusts the PROXY protocol from the pod network: only the
      # edge proxy may connect, or any pod could claim any address.
      name = "no other pod reaches the gateway directly";
      steps = [
        {
          desc = "a pod (BusyBox, from the preloaded HAProxy image, whatever its version)";
          succeed = "${k} -n default run probe --image=${probeImage} --restart=Never --command -- sleep 600 >/dev/null";
        }
        {
          waitUntil = "${k} -n default wait --for=condition=Ready pod/probe --timeout=10s";
          timeout = 300;
        }
        {
          desc = "reaches the edge proxy (so nc and cluster DNS work: the next failure is the policy)";
          waitUntil = "${k} -n default exec probe -- nc -w 5 haproxy.gateway-system.svc.cluster.local 443 </dev/null";
          timeout = 60;
        }
        {
          desc = "can't open a connection to the gateway's listeners (the NetworkPolicy)";
          fail = "${k} -n default exec probe -- nc -w 5 traefik.gateway-system.svc.cluster.local 443 </dev/null";
        }
      ];
    }
    {
      # Default-deny ingress in every app's namespace (lib/apps/isolation.nix).
      name = "apps are isolated from each other";
      steps = [
        {
          desc = "the other apps run (their readiness probes come from the node: not blocked)";
          waitUntil = "${k} -n friend rollout status deploy/friend --timeout=10s && ${k} -n stranger rollout status deploy/stranger --timeout=10s";
          timeout = 300;
        }
        {
          desc = "a pod in each of their namespaces";
          succeed =
            lib.concatMapStringsSep "\n"
              (
                ns:
                "${k} -n ${ns} run probe --image=${probeImage} --restart=Never --command -- sleep 600 >/dev/null"
              )
              [
                "friend"
                "stranger"
              ];
        }
        {
          waitUntil = "${k} -n friend wait --for=condition=Ready pod/probe --timeout=10s && ${k} -n stranger wait --for=condition=Ready pod/probe --timeout=10s";
          timeout = 300;
        }
        {
          desc = "allowFrom: friend's pods reach whoami";
          waitUntil = "${k} -n friend exec probe -- nc -w 5 whoami.whoami.svc.cluster.local 80 </dev/null";
          timeout = 120;
        }
        {
          desc = "stranger's pod reaches the edge proxy (cluster DNS and nc work: the next failure is the policy)";
          waitUntil = "${k} -n stranger exec probe -- nc -w 5 haproxy.gateway-system.svc.cluster.local 443 </dev/null";
          timeout = 60;
        }
        {
          desc = "stranger's pod can't connect to whoami (not in its allowFrom)";
          fail = "${k} -n stranger exec probe -- nc -w 5 whoami.whoami.svc.cluster.local 80 </dev/null";
        }
        {
          desc = "nor to friend (an app without allowFrom lets no other app in)";
          fail = "${k} -n stranger exec probe -- nc -w 5 friend.friend.svc.cluster.local 80 </dev/null";
        }
        {
          desc = "the gateway still reaches whoami";
          succeed = "curl -sS --max-time 10 --cacert /tmp/ca.crt --resolve ${host}:443:${ip} https://${host}/ | grep -c '^Hostname: whoami' >/dev/null";
        }
      ];
    }
  ];

  onFailure = [
    "curl -sv --max-time 10 --resolve ${host}:80:${ip} http://${host}/ 2>&1 | grep -E '^[<>] '"
    "${k} get pods -A -o wide"
    "${k} -n gateway-system get gateway nixlab -o yaml | tail -60"
    "${k} get httproute -A -o yaml | grep -A12 'status:'"
    "${k} -n gateway-system get certificate,certificaterequest,secret"
    "${k} -n gateway-system describe certificate | tail -30"
    "${k} -n gateway-system logs deploy/traefik --tail=60"
    "${k} -n gateway-system logs deploy/haproxy --tail=30"
    "${k} -n dns-system logs deploy/cert-manager --tail=40"
    "${k} get svc -A -o wide"
    "${k} get networkpolicy -A -o wide"
    {
      on = "client";
      cmd = "ip -4 -o addr; getent ahostsv4 tmaster; curl -sk -v --max-time 10 --resolve ${host}:443:${ip} https://${host}/";
    }
  ];
}
