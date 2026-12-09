# NixOS VM test of a fresh cluster bootstrapping by itself, the way a real
# one does: Argo CD (or Flux, engine = "flux") syncs every layer (MetalLB, the gateway, cert-manager with
# the internal CA, Longhorn, the VPN, a web app) from the rendered
# branch, which the machine serves itself as a git repository. Checks that,
# with nobody touching anything:
# - every Application ends up Synced and Healthy (sync waves, Longhorn's
#   one-time first sync, a gateway whose certificates come later, Secrets
#   for namespaces another app creates); with Flux, every Kustomization but
#   the suspended Longhorn Ready
# - the web app answers HTTPS through the edge proxy and the gateway
# - with single sign-on (the Argo CD flavor), the platform's web UIs without
#   a login of their own (Longhorn, Prometheus, Alertmanager) let in only
#   the admin group's VPN users, through nixlab's login (oauth2-proxy, a
#   client of Dex), from a second machine ("vpnclient", .2: machines are
#   numbered by name) that is first on the LAN without the VPN, then alice
#   (admin) and bob (family) over it:
#   - ca.<domain> serves the CA's certificate, which every page then
#     verifies against, and nothing private
#   - argocd.<domain> answers on the LAN with its own login page
#   - without a session, each of the three sends you to the login, never to
#     the app, forged identity headers or not; without the VPN that login
#     goes nowhere (the provider is only on it)
#   - alice logs in (Dex, over the VPN) and reaches all three with one
#     session
#   - bob gets an identity from Dex but the login refuses it (403), and he
#     never reaches any of the three
#
# The VM has no internet: images are preloaded (images.nix), and the served
# branch drops their registry digests (preloaded images keep only the tag).
{
  allPodsReady,
  pkgs,
  images,
  k,
  mkVmLab,
  mkVmTest,
  vmNode,
  overrides,
  extraAppModules,
  engine ? "argocd",
  name ? null,
}:

let
  inherit (pkgs) lib;
  flux = engine == "flux";
  # The test's name (and its group of preloaded images, pins/lock.json vmTests).
  testName =
    if name != null then
      name
    else if flux then
      "vm-flux-bootstrap"
    else
      "vm-bootstrap";
  lab = mkVmLab {
    inherit overrides extraAppModules;
  };
  bootstrap = if flux then "flux-bootstrap" else "argocd-bootstrap";

  # With single sign-on: the web UIs behind nixlab's login, from a VPN client.
  login = overrides.sso.enable or false;
  domain = "yourdomain.example.com";
  # The gateway (MetalLB's), and the VPN's server address (the provider).
  gatewayIp = "192.168.1.193";
  vpnServer = "10.0.100.1";
  # The UIs behind the login, each at a page only the app itself answers
  # (and what's in it): Longhorn's API through its UI (the node), Prometheus'
  # and Alertmanager's own.
  protected = {
    longhorn = {
      path = "/v1/nodes";
      answers = ''"id": ?"tmaster"'';
    };
    prometheus = {
      path = "/api/v1/status/buildinfo";
      answers = ''"status": ?"success"'';
    };
    alertmanager = {
      path = "/api/v2/status";
      answers = ''"versionInfo"'';
    };
  };
  urlOf = ui: "https://${ui}.${domain}${protected.${ui}.path}";
  # A session's cookie (oauth2-proxy splits a big one: _0, _1, ...), not
  # the login's CSRF one, in a cookie jar.
  hasSession = jar: "grep -qP '\\t_nixlab_admin_login(_[0-9]+)?\\t' ${jar}";
  # ui-get [--no-follow] <url> [curl arguments]: a browser of sorts, trusting
  # only the CA from ca.<domain> (/tmp/ca.crt), with a cookie jar ($JAR,
  # /tmp/jar by default), the lab's hosts at the gateway and the provider
  # at the VPN's server address. Follows redirects (not with --no-follow),
  # granting Dex's approval page as a user would, each hop on stderr;
  # prints the last response's code, its URL and where it redirects to (if
  # it does), its body in /tmp/body.
  uiGet = pkgs.writeShellApplication {
    name = "ui-get";
    runtimeInputs = [ pkgs.curl ];
    text = ''
      follow=1
      if [[ ''${1:-} == --no-follow ]]; then follow=""; shift; fi
      url=$1; shift
      jar=''${JAR:-/tmp/jar}
      c=(curl -sS --max-time 20 --cacert /tmp/ca.crt -b "$jar" -c "$jar" -o /tmp/body -w '%{http_code} %{redirect_url}'
        ${
          lib.concatMapStringsSep " " (h: "--resolve ${h}.${domain}:443:${gatewayIp}") [
            "argocd"
            "longhorn"
            "prometheus"
            "alertmanager"
            "admin-login"
            "ca"
          ]
        } --resolve auth.${domain}:443:${vpnServer} "$@")
      approve=()
      for _ in $(seq 12); do
        r=$("''${c[@]}" "''${approve[@]}" "$url")
        code=''${r%% *} next=''${r#* }
        echo "$code $url ''${approve[*]} -> ''${next:--}" >&2
        if [[ -n $follow && $code == 30[12378] && -n $next ]]; then url=$next approve=(); continue; fi
        # Dex's approval page (oauth2-proxy asks for it: approval_prompt=force):
        # grant it, as its form's button does.
        if [[ -n $follow && $code == 200 && $url == "https://auth.${domain}/approval?"* && ''${#approve[@]} == 0 ]]; then
          approve=(-d approval=approve)
          continue
        fi
        echo "$code $url $next"
        exit 0
      done
      echo "too many redirects" >&2
      exit 1
    '';
  };
  # Without a session (in the cookie jar): the UI sends you to the
  # provider's login, for the login's client, back to its callback (extra:
  # curl arguments).
  toLogin = jar: ui: extra: ''
    r=$(JAR=${jar} ui-get --no-follow ${urlOf ui} ${extra}); echo "$r" >&2
    [[ $r == "302 "* ]]
    loc=''${r##* }
    [[ $loc == "https://auth.${domain}/auth?"* ]]
    [[ $loc == *client_id=admin-login* ]]
    [[ $loc == *"redirect_uri=https%3A%2F%2Fadmin-login.${domain}%2Foauth2%2Fcallback"* ]]
  '';
  # Each protected UI, as a step on the client.
  eachUi =
    desc: check:
    map (ui: {
      on = "vpnclient";
      desc = "${ui}: ${desc}";
      succeed = check ui;
    }) (builtins.attrNames protected);
  wgInterface = key: address: {
    autostart = false;
    address = [ "${address}/32" ];
    privateKeyFile = "${key}";
    peers = [
      {
        # The server's (tests/vm/secrets.yaml), at its MetalLB address.
        publicKey = "xHj/P5VNjPgwh/3dk0M+PV8O8TFV+5JSQIxKIpw2m3g=";
        endpoint = "192.168.1.194:51820";
        allowedIPs = [ "10.0.100.0/24" ];
        persistentKeepalive = 5;
      }
    ];
  };
  # The rendered branch, served to the engine (gitRepository in the lab).
  repo = import ./rendered-repo.nix {
    inherit pkgs;
    env = lab.nixidyEnv.environmentPackage;
    before = [ "${bootstrap}.service" ];
    restartIfChanged = true;
  };
  # One line per app: name, then its state.
  apps =
    if flux then
      "${k} -n flux-system get kustomizations -o custom-columns='A:.metadata.name,R:.status.conditions[?(@.type==\"Ready\")].status,S:.spec.suspend' --no-headers"
    else
      repo.argoApps;
  # The apps that aren't there yet (Longhorn stays suspended with Flux).
  notDone =
    if flux then
      "${apps} | awk '$3 != \"true\" && $2 != \"True\"'"
    else
      "${apps} | grep -v 'Synced *Healthy'";
in
mkVmTest {
  name = "nixlab-" + lib.removePrefix "vm-" testName;
  inherit lab;

  # alice's and bob's VPN connections (tests/labs.nix), one at a time.
  extraNodes = lib.optionalAttrs login {
    vpnclient = {
      networking.wg-quick.interfaces = {
        wg-alice = wgInterface ./alice-wg-private.key "10.0.100.2";
        wg-bob = wgInterface ./wg-client2-test.key "10.0.100.3";
      };
      environment.systemPackages = [
        uiGet
        pkgs.curl
        pkgs.openssl
        pkgs.iputils
      ];
    };
  };

  node =
    { config, ... }:
    {
      imports = [
        (vmNode lab "tmaster" {
          memory = 8192;
          cores = 6;
          diskSize = 8192;
          persist = 24576;
          images = builtins.attrValues images.${testName};
          unsafeCache = true;
        })
        repo.module
      ];
      networking.firewall.allowedTCPPorts = [ 7946 ];
      networking.firewall.allowedUDPPorts = [ 7946 ];
      # What the master applies from the render itself (the pod network's and
      # the controller's bootstraps): by tag, like the served branch.
      modules.k8s.stripImageDigests = true;
      environment.systemPackages = [ pkgs.curl ];
      # The log's timeline of the convergence: each app's state when it
      # changes, and the end of a container's last run each time it restarts
      # (a crash loop holds up the apps after it).
      systemd.services.nixlab-test-progress = {
        wantedBy = [ "multi-user.target" ];
        after = [ "k3s.service" ];
        path = [
          config.services.k3s.package
          pkgs.jq
          pkgs.diffutils
          pkgs.gnused
        ];
        script = ''
          prev=
          mkdir -p /run/nixlab-test-progress && cd /run/nixlab-test-progress
          while sleep 5; do
            cur=$(${apps} 2>/dev/null | tr -s ' ' | sort) || continue
            if [ "$cur" != "$prev" ]; then
              diff <(echo "$prev") <(echo "$cur") | sed -n 's/^> /app: /p'
              prev=$cur
            fi
            ${k} get pods -A -o json 2>/dev/null \
              | jq -r '.items[] | .metadata as $m | .status.containerStatuses[]?
                  | select(.restartCount > 0) | "\($m.namespace) \($m.name) \(.name) \(.restartCount)"' \
              | while read -r ns pod c n; do
                  [ -e "$ns.$pod.$c.$n" ] && continue
                  touch "$ns.$pod.$c.$n"
                  echo "restart $n of $ns/$pod/$c; its last run ended with:"
                  ${k} -n "$ns" logs "$pod" -c "$c" --previous --tail=5 2>&1 | sed 's/^/  /'
                done
          done
        '';
      };
    };

  subtests = [
    {
      name = "the cluster comes up and ${if flux then "Flux" else "Argo CD"} bootstraps it";
      steps = [
        { waitForUnit = "k3s.service"; }
        # k3s imports every preloaded image before its kubelet starts: minutes.
        {
          waitUntil = "${k} get nodes | grep -w Ready";
          timeout = 1800;
        }
        { waitForUnit = "rendered-repo.service"; }
        { waitUntil = "curl -sf http://192.168.1.1:8000/rendered.git/info/refs | grep -c k8s-rendered"; }
        # (It finishes once Longhorn's first sync is checked: synced, or
        # with Flux its manager running.)
        {
          waitForUnit = "${bootstrap}.service";
          timeout = 1800;
        }
      ];
    }
    {
      name = "every app ends up ${if flux then "Ready" else "Synced and Healthy"}, by itself";
      steps = [
        {
          desc = "all of them exist";
          waitUntil = "[ $(${apps} | wc -l) -ge ${
            toString (builtins.length (builtins.attrNames lab.nixidyEnv.config.applications) - 1)
          } ]";
          timeout = 1800;
        }
        {
          desc = "and all of them are ${if flux then "Ready" else "Synced and Healthy"}";
          waitUntil = "[ -z \"$(${notDone})\" ]";
          timeout = 2400;
        }
      ];
    }
    (allPodsReady { })
    {
      name = "the web app answers through the edge proxy and the gateway";
      steps = [
        {
          waitUntil = "curl -skf --resolve whoami.yourdomain.example.com:443:192.168.1.193 https://whoami.yourdomain.example.com/ | grep -c Hostname";
          timeout = 600;
        }
      ];
    }
  ]
  ++ lib.optionals (overrides.longhorn.enable or true) [
    {
      name = "Longhorn's first sync went through without help";
      # (Retried: on a slow runner etcd can stall long enough for k3s to
      # restart, and a read then finds no API server for a moment.)
      steps =
        lib.optional (!flux) {
          waitUntil = "[ \"$(${k} -n argocd get application longhorn -o jsonpath='{.status.operationState.phase}')\" = Succeeded ]";
        }
        ++ lib.optional flux {
          desc = "and Flux leaves it alone (suspended)";
          waitUntil = "[ \"$(${k} -n flux-system get kustomization longhorn -o jsonpath='{.spec.suspend}')\" = true ]";
        }
        ++ [
          { waitUntil = "${k} -n longhorn-system get nodes.longhorn.io tmaster"; }
          {
            desc = "the master's gated sync finds it up to date (nothing to apply)";
            succeed = "systemctl start nixlab-longhorn-update.service && grep '^applied in-sync' /var/lib/nixlab-longhorn-update/status";
          }
        ];
    }
  ]
  ++ lib.optionals login [
    {
      name = "the login lets in only the admin group's VPN users";
      steps = [
        {
          desc = "by the email single sign-on gives them: alice's, not bob's";
          succeed = "[ \"$(${k} -n admin-login get configmap admin-login-emails -o jsonpath='{.data.emails}')\" = alice@auth.${domain} ]";
        }
        {
          waitUntil = "${k} -n admin-login rollout status deploy/admin-login --timeout=10s";
          timeout = 600;
        }
      ];
    }
    {
      name = "on the LAN without the VPN: the CA, Argo CD's own login, and no way past nixlab's";
      steps = [
        {
          on = "vpnclient";
          waitForUnit = "multi-user.target";
        }
        {
          on = "vpnclient";
          desc = "ca.<domain> serves one certificate, the CA's";
          waitUntil = "curl -skf --max-time 10 --resolve ca.${domain}:443:${gatewayIp} -o /tmp/ca.crt https://ca.${domain}/nixlab-ca.crt && [ \"$(grep -c 'BEGIN CERTIFICATE' /tmp/ca.crt)\" = 1 ] && openssl x509 -in /tmp/ca.crt -noout -subject -fingerprint -sha256";
          timeout = 600;
        }
        {
          on = "vpnclient";
          desc = "...nothing private, and the lab's certificates are its (the page verifies against it)";
          succeed = ''
            ! grep -q 'PRIVATE KEY' /tmp/ca.crt || exit 1
            curl -sSf --max-time 10 --cacert /tmp/ca.crt --resolve ca.${domain}:443:${gatewayIp} -o /tmp/page https://ca.${domain}/
            grep -q nixlab-ca.crt /tmp/page
            ! grep -q 'PRIVATE KEY' /tmp/page || exit 1
            for p in /tls.key /ca.key /nixlab-ca.key /cert/tls.key /cert/../cert/tls.key /page/../cert/tls.key; do
              [ "$(curl -s --path-as-is --max-time 10 --cacert /tmp/ca.crt --resolve ca.${domain}:443:${gatewayIp} -o /dev/null -w '%{http_code}' "https://ca.${domain}$p")" = 404 ]
            done
          '';
        }
        {
          on = "vpnclient";
          desc = "argocd.<domain> answers with Argo CD's own login page";
          waitUntil = "r=$(JAR=/tmp/argocd ui-get https://argocd.${domain}/); echo \"$r\" >&2; [[ $r == \"200 https://argocd.${domain}/ \"* ]] && grep -q '<title>Argo CD</title>' /tmp/body";
          timeout = 300;
        }
      ]
      ++ eachUi "without a session, sent to the login" (
        ui: "rm -f /tmp/none\n" + toLogin "/tmp/none" ui ""
      )
      ++ eachUi "forged identity headers don't help" (
        ui:
        toLogin "/tmp/none" ui
          "-H 'X-Auth-Request-User: alice' -H 'X-Auth-Request-Email: alice@auth.${domain}' -H 'X-Forwarded-User: alice' -H 'X-Forwarded-Email: alice@auth.${domain}' -H 'X-Remote-User: alice'"
      )
      ++ [
        {
          on = "vpnclient";
          desc = "the login goes nowhere without the VPN (the provider is only on it): no session";
          succeed = ''
            rm -f /tmp/lan
            if JAR=/tmp/lan ui-get ${urlOf "longhorn"}; then exit 1; fi
            ! ${hasSession "/tmp/lan"}
          '';
        }
        {
          on = "vpnclient";
          desc = "...and the gateway doesn't serve the provider";
          succeed = "! curl -s --max-time 10 --cacert /tmp/ca.crt --resolve auth.${domain}:443:${gatewayIp} https://auth.${domain}/.well-known/openid-configuration | grep -q issuer";
        }
      ];
    }
    {
      name = "alice (admin) logs in over the VPN and reaches all three";
      steps = [
        {
          on = "vpnclient";
          succeed = "systemctl start wg-quick-wg-alice.service";
        }
        {
          on = "vpnclient";
          waitUntil = "ping -c1 -W2 ${vpnServer}";
          timeout = 300;
        }
      ]
      ++ eachUi "over the VPN too, without a session: sent to the login" (ui: toLogin "/tmp/none" ui "")
      ++ [
        {
          on = "vpnclient";
          desc = "a login through Dex and nixlab's login, back to Longhorn";
          waitUntil = ''
            rm -f /tmp/alice
            r=$(JAR=/tmp/alice ui-get ${urlOf "longhorn"} 2>/tmp/hops); cat /tmp/hops >&2; echo "$r" >&2
            [[ $r == "200 ${urlOf "longhorn"} "* ]]
            grep -qE '${protected.longhorn.answers}' /tmp/body
            grep -q '^302 https://auth.${domain}/auth?' /tmp/hops
            grep -q '^302 https://admin-login.${domain}/oauth2/callback?' /tmp/hops
            ${hasSession "/tmp/alice"}
          '';
          timeout = 300;
        }
      ]
      ++ eachUi "with that one session, the app itself answers" (ui: ''
        r=$(JAR=/tmp/alice ui-get --no-follow ${urlOf ui}); echo "$r" >&2
        [[ $r == "200 "* ]]
        grep -qE '${protected.${ui}.answers}' /tmp/body
      '');
    }
    {
      name = "bob (family) gets an identity, but never past the login";
      steps = [
        {
          on = "vpnclient";
          succeed = "systemctl stop wg-quick-wg-alice.service && systemctl start wg-quick-wg-bob.service";
        }
        {
          on = "vpnclient";
          waitUntil = "ping -c1 -W2 ${vpnServer}";
          timeout = 300;
        }
        {
          on = "vpnclient";
          desc = "Dex signs him in; nixlab's login refuses him (403), with no session";
          succeed = ''
            rm -f /tmp/bob
            r=$(JAR=/tmp/bob ui-get ${urlOf "longhorn"} 2>/tmp/hops); cat /tmp/hops >&2; echo "$r" >&2
            [[ $r == "403 https://admin-login.${domain}/oauth2/callback?"* ]]
            grep -q '^302 https://auth.${domain}/auth?' /tmp/hops
            ! ${hasSession "/tmp/bob"}
          '';
        }
      ]
      ++ eachUi "bob is sent back to the login, never to the app" (ui: toLogin "/tmp/bob" ui "");
    }
  ];

  onFailure = [
    "${apps}"
    (
      if flux then
        "${k} -n flux-system get kustomizations,gitrepositories -o json | ${pkgs.jq}/bin/jq -r '.items[] | select(.spec.suspend != true) | (.status.conditions // [] | map(select(.type == \"Ready\")) | first) as $r | select($r.status != \"True\") | \"\\(.kind)/\\(.metadata.name): \\($r.reason // \"-\") \\($r.message // \"\" | .[0:300])\"'"
      else
        "${k} -n argocd get applications -o json | ${pkgs.jq}/bin/jq -r '.items[] | select(.status.sync.status != \"Synced\" or .status.health.status != \"Healthy\") | \"\\(.metadata.name): \\(.status.operationState.phase // \"-\") \\(.status.operationState.message // \"\" | .[0:300])\", (.status.operationState.syncResult.resources // [] | .[] | select(.status != \"Synced\") | \"  failed: \\(.kind)/\\(.name): \\(.message // \"\" | .[0:300])\"), (.status.resources // [] | .[] | select(.status != \"Synced\") | \"  out of sync: \\(.kind)/\\(.name)\")'"
    )
    "${k} get pods -A | grep -vE 'Running|Completed'"
    # Why a node isn't Ready (e.g. no pod network), and the pod network itself.
    "${k} get nodes -o jsonpath='{range .items[*]}{.metadata.name}: {range .status.conditions[*]}{.type}={.status} {.message}; {end}{\"\\n\"}{end}'"
    "${k} -n kube-system get daemonsets,pods -o wide"
    "${k} -n kube-system logs ds/cilium --tail=40 --all-containers 2>&1 | tail -40"
    "ls -la /var/lib/rancher/k3s/agent/etc/cni/net.d /var/lib/rancher/k3s/data/cni 2>&1 | head -30"
    "journalctl -u ${bootstrap} --no-pager | tail -30"
  ]
  ++ lib.optionals login [
    {
      on = "vpnclient";
      cmd = "wg show; ip -br addr; ip route; head -c 1000 /tmp/body; echo; cat /tmp/hops; cut -f1-6 /tmp/alice /tmp/bob";
    }
    "${k} -n admin-login logs deploy/admin-login --tail=40"
    "${k} -n wireguard-system logs deploy/wireguard -c dex --tail=40"
    "${k} -n wireguard-system logs deploy/wireguard -c caddy --tail=20"
    "${k} -n longhorn-system get middleware,httproute -o yaml | head -80"
    "${k} -n gateway-system logs deploy/traefik --tail=30"
  ];
}
