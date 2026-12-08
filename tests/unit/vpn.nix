# The VPN: an app's traffic through one (gluetun), and WireGuard without Kubernetes.
{
  baseVars,
  expect,
  is,
  k8sVars,
  labs,
  lib,
  master,
  mkTestLab,
  object,
  pkgs,
  soloMaster,
  testLib,
}:

let
  pod = lab: (object lab "wireguard" "Deployment" "wireguard").spec.template.spec;
  container = lab: name: lib.findFirst (c: c.name == name) null (pod lab).containers;
  certsVolume = lab: lib.findFirst (v: v.name == "certs") null (pod lab).volumes;
  # A script of the VPN pod, run in the sandbox: its paths under $R (each
  # pattern's path, from its first /).
  underR =
    patterns: script:
    pkgs.writeText "script" (
      builtins.replaceStrings patterns (map (
        p:
        let
          i = builtins.stringLength (lib.head (lib.splitString "/" p));
        in
        builtins.substring 0 i p + "$R" + builtins.substring i (builtins.stringLength p) p
      ) patterns) script
    );
  # busybox's applets only, as in the pod's Alpine images.
  busybox = "mkdir bb && busybox --install -s \"$PWD/bb\"";
  wgKey = c: lib.strings.replicate 43 c + "=";
in
{
  # The init container that writes wg0.conf (default lab: alice and bob),
  # against fake keys: a user whose key is missing, empty or not a key is
  # left out, and the others still get in (one bad PublicKey would make
  # wg-quick refuse the whole file); without the server's key, it fails.
  vpn-setup-config =
    let
      init = lib.head (pod labs.default).initContainers;
      script = underR [ "/config-template" "/config" "/secrets" ] (lib.head init.args);
      template =
        pkgs.writeText "wg0.conf.template"
          (object labs.default "wireguard" "ConfigMap" "wireguard-config").data."wg0.conf.template";
    in
    testLib.mkSandboxTest {
      name = "vpn-setup-config";
      runtimeInputs = [ pkgs.busybox ];
      setup = ''
        ${busybox}
        export R=$PWD/r
        fresh() {
          rm -rf "$R"; mkdir -p "$R/config-template" "$R/config" "$R/secrets"
          # Writable, as a ConfigMap's files are (0644), not the store's.
          install -m 644 ${template} "$R/config-template/wg0.conf.template"
          echo "PublicKey = __SERVER_PUBLIC_KEY__" > "$R/config-template/alice"
          printf %s ${wgKey "s"} > "$R/secrets/server-private-key"
          printf %s ${wgKey "p"} > "$R/secrets/server-public-key"
          printf %s vpn.example.com > "$R/secrets/wg-server-endpoint"
          printf %s ${wgKey "a"} > "$R/secrets/alice_wg_public_key"
          printf '%s\n' ${wgKey "b"} > "$R/secrets/bob_wg_public_key"
        }
        setup() { PATH=$PWD/bb $PWD/bb/sh ${script} 2> err; }
        conf=r/config/wg_confs/wg0.conf
        peers() { grep -c '^\[Peer\]$' $conf || true; }
        # No match (not `! grep`: set -e ignores it in the middle of a step;
        # and not a missing file).
        none() { local rc=0; grep -q "$@" || rc=$?; [ $rc = 1 ]; }
      '';
      steps = [
        {
          desc = "every key there: every peer, the server's key, the client configs filled in";
          succeed = ''
            fresh; setup
            [ "$(peers)" = 2 ]
            grep -x 'PrivateKey = ${wgKey "s"}' $conf
            grep -x 'PublicKey = ${wgKey "a"}' $conf
            grep -x 'PublicKey = ${wgKey "b"}' $conf
            grep -x 'AllowedIPs = 10.0.100.3/32' $conf
            none __ $conf
            grep -x 'PublicKey = ${wgKey "p"}' r/config/alice
          '';
        }
        {
          desc = "a user's key not in the Secret yet: only that peer is left out, loudly";
          succeed = ''
            fresh; rm r/secrets/bob_wg_public_key; setup
            [ "$(peers)" = 1 ]
            grep -x 'PublicKey = ${wgKey "a"}' $conf
            none 'AllowedIPs = 10.0.100.3/32' $conf
            grep 'VPN user bob left out' err
          '';
        }
        {
          desc = "an empty key, or one that isn't a WireGuard key: left out too (never an empty PublicKey)";
          succeed = ''
            fresh; : > r/secrets/bob_wg_public_key; setup
            [ "$(peers)" = 1 ]
            none -E '^PublicKey = *$' $conf
            fresh; echo test > r/secrets/alice_wg_public_key; setup
            [ "$(peers)" = 1 ]
            grep -x 'PublicKey = ${wgKey "b"}' $conf
            grep 'VPN user alice left out' err
          '';
        }
        {
          desc = "no server key: the pod fails, saying why";
          succeed = ''
            fresh; rm r/secrets/server-private-key
            if setup; then exit 1; fi
            grep 'no valid server-private-key' err
          '';
        }
      ];
    };

  # The VPN pod with certificates not issued yet: it still starts (they're
  # optional; WireGuard doesn't use them), and Caddy serves the sites whose
  # certificate is there. Reloads (renewals) wait for requests 10s at most;
  # Caddy's admin API, for the reload, is a socket in its container only.
  vpn-certs = expect "vpn-certs" [
    (is (
      lib.all (s: s.secret.optional) (certsVolume labs.sso).projected.sources
      && lib.all (s: s.secret.optional) (certsVolume labs.exposure).projected.sources
    ) "every certificate is optional: a missing one doesn't hold the pod at FailedMount")
    (is (
      !(lib.any (m: m.name == "certs") (container labs.sso "wireguard").volumeMounts)
      && !(lib.any (m: m.name == "certs") (lib.head (pod labs.sso).initContainers).volumeMounts)
    ) "WireGuard doesn't need them")
    (is (lib.all
      (
        lab:
        lib.hasInfix "grace_period 10s"
          (object lab "wireguard" "ConfigMap" "wireguard-config").data.Caddyfile
      )
      [
        labs.sso
        labs.exposure
      ]
    ) "a reload waits for open requests 10s at most (both Caddyfiles)")
    (is
      (lib.all
        (
          lab:
          lib.hasInfix "admin unix//tmp/caddy-admin.sock"
            (object lab "wireguard" "ConfigMap" "wireguard-config").data.Caddyfile
        )
        [
          labs.sso
          labs.exposure
        ]
      )
      "Caddy's admin API (for the reload) is a socket in its container, not on the network (both Caddyfiles)"
    )
  ];

  # The Caddy wrapper, with a stand-in caddy that keeps the config it's
  # given: only the sites whose certificate is there; and on a renewal
  # (polled every second here, not every minute), a reload, not a restart.
  vpn-caddy-sites =
    let
      # The files it reads under $R (not the paths in the Caddyfile's text,
      # which its awk program matches).
      wrapper = underR [ "/etc/caddy/Caddyfile" "/tmp/Caddyfile" "=/certs" "cat /certs" ] (
        builtins.replaceStrings [ "sleep 60" ] [ "sleep 1" ] (
          lib.elemAt (container labs.sso "caddy").command 2
        )
      );
      caddyfile =
        pkgs.writeText "Caddyfile"
          (object labs.sso "wireguard" "ConfigMap" "wireguard-config").data.Caddyfile;
      secrets = map (s: s.secret.name) (certsVolume labs.sso).projected.sources;
      vpnCert = lib.head (lib.remove "sso-tls" secrets);
      fakeCaddy = pkgs.writeScriptBin "caddy" ''
        #!${pkgs.busybox}/bin/sh
        # run: keeps the config (with RENEW, keeps running); reload: keeps
        # the new config and its arguments, and stops the wrapper.
        cp "$3" "$R/served"
        case $1 in
          run) echo run >> "$R/runs"; [ -n "$RENEW" ] || kill -TERM $PPID; exec sleep 100 ;;
          reload) echo "$@" > "$R/reloaded"; kill -TERM $PPID ;;
        esac
      '';
    in
    testLib.mkSandboxTest {
      name = "vpn-caddy-sites";
      runtimeInputs = [ pkgs.busybox ];
      setup = ''
        ${busybox}
        export R=$PWD/r HOME=$PWD
        fresh() { rm -rf "$R"; mkdir -p "$R/tmp"; install -D -m 644 ${caddyfile} "$R/etc/caddy/Caddyfile"; }
        cert() { mkdir -p "$R/certs/$1"; echo crt > "$R/certs/$1/tls.crt"; echo key > "$R/certs/$1/tls.key"; }
        wrap() { PATH=${fakeCaddy}/bin:$PWD/bb $PWD/bb/timeout 30 $PWD/bb/sh ${wrapper} 2> err; }
        none() { local rc=0; grep -q "$@" || rc=$?; [ $rc = 1 ]; }
        parses() { ${pkgs.caddy}/bin/caddy adapt --config r/served --adapter caddyfile > /dev/null; }
      '';
      steps = [
        {
          desc = "two certificates (${toString secrets}), so the test means something";
          succeed = "[ ${toString (builtins.length secrets)} = 2 ]";
        }
        {
          desc = "no certificate yet: Caddy starts with no site";
          succeed = ''
            fresh; wrap
            none 'tls /certs' r/served
            grep -c 'admin unix//tmp/caddy-admin.sock' r/served
            grep 'no certificate sso-tls yet' err
            parses
          '';
        }
        {
          desc = "only single sign-on's: its site alone";
          succeed = ''
            fresh; cert sso-tls; wrap
            grep -c 'certs/sso-tls/tls.crt' r/served
            none '${vpnCert}' r/served
            grep 'no certificate ${vpnCert} yet' err
            parses
          '';
        }
        {
          desc = "a certificate without its key isn't there yet";
          succeed = ''
            fresh; cert sso-tls; mkdir -p r/certs/${vpnCert}; echo crt > r/certs/${vpnCert}/tls.crt; wrap
            none '${vpnCert}' r/served
          '';
        }
        {
          desc = "every certificate: the whole Caddyfile";
          succeed = ''
            fresh; cert sso-tls; cert ${vpnCert}; wrap
            cmp r/served ${caddyfile}
          '';
        }
        {
          desc = "a renewal (here, a new certificate) reloads Caddy through its admin socket, no restart";
          succeed = ''
            fresh; cert sso-tls
            export RENEW=1; wrap > out & w=$!; unset RENEW
            until [ -f r/runs ]; do sleep 1; done
            cert ${vpnCert}
            wait $w
            grep 'certificate renewed: reloading Caddy' out
            none restarting out
            grep -c '^reload --config .*/tmp/Caddyfile --adapter caddyfile --address unix//tmp/caddy-admin.sock --force$' r/reloaded
            [ "$(cat r/runs)" = run ]
            cmp r/served ${caddyfile}
          '';
        }
      ];
    };

  # An app's outgoing traffic through a VPN (gluetun).
  vpn-egress =
    let
      pod =
        (lib.findFirst (
          o: o.kind == "Deployment"
        ) null labs.vpn-egress.nixidyEnv.config.applications.dl.objects).spec.template.spec;
      vpn = lib.head pod.initContainers;
      env = lib.listToAttrs (map (e: lib.nameValuePair e.name (e.value or e.valueFrom)) vpn.env);
    in
    expect "vpn-egress" [
      (is (
        vpn.name == "vpn" && vpn.restartPolicy == "Always"
      ) "gluetun runs as a native sidecar: it's up before the app, so nothing leaks at start")
      (is (
        vpn.securityContext.capabilities.add == [ "NET_ADMIN" ] && !(vpn.securityContext ? privileged)
      ) "it needs NET_ADMIN, not privileged")
      (is (
        env.VPN_SERVICE_PROVIDER == "mullvad"
        && env.SERVER_COUNTRIES == "Netherlands"
        && env.VPN_TYPE == "wireguard"
      ) "the provider and settings")
      (is (
        env.WIREGUARD_PRIVATE_KEY == {
          secretKeyRef = {
            name = "dl-vpn";
            key = "private-key";
          };
        }
      ) "the credentials come from a Secret")
      (is (
        env.FIREWALL_INPUT_PORTS == "8080"
        && env.FIREWALL_OUTBOUND_SUBNETS == "10.42.0.0/16,10.43.0.0/16"
        && env.DNS_KEEP_NAMESERVER == "on"
      ) "the gateway still reaches the app, and the app still uses cluster DNS and Services")
      (is (vpn ? startupProbe) "the app starts once the tunnel is up")
    ];

  # The VPN without Kubernetes: wg0 on the master, from the same users and keys.
  native-vpn =
    let
      lab = mkTestLab {
        overrides = {
          profile = "single";
          kubernetes.enable = false;
          vpn.enable = true;
        };
        replace.nodes.tmaster = soloMaster "192.168.1.10";
      };
      m = master lab;
      conf = m.sops.templates."nixlab-wg0.conf".content;
      # The script a wg-quick hook runs (the path cut out of conf, which
      # keeps its context, so it can be read).
      hook =
        name:
        let
          parts = builtins.match "(.*${name} = )([^\n]*)\n.*" conf;
        in
        builtins.readFile (
          builtins.substring (builtins.stringLength (lib.elemAt parts 0)) (builtins.stringLength (
            lib.elemAt parts 1
          )) conf
        );
      up = hook "PostUp";
      down = hook "PostDown";
      fw = m.networking.firewall.extraCommands;
    in
    expect "native-vpn" [
      (is (
        m.networking.wg-quick.interfaces.wg0.configFile == m.sops.templates."nixlab-wg0.conf".path
      ) "wg0 from a sops template (keys never in the store)")
      (is (
        m.sops.templates."nixlab-wg0.conf".restartUnits == [ "wg-quick-wg0.service" ]
      ) "a change of peers restarts wg0 (a removed user loses access at the deploy)")
      (is (
        lib.hasInfix "AllowedIPs = 10.0.100.2/32" conf && lib.hasInfix "AllowedIPs = 10.0.100.3/32" conf
      ) "a peer per enabled user, at its VPN address")
      (is (
        m.sops.secrets.nixlab-wg-peer-alice.key == "stringData/alice_wg_public_key"
        && lib.hasSuffix "wireguard-system/wireguard-secrets.yaml" (
          toString m.sops.secrets.nixlab-wg-server-key.sopsFile
        )
      ) "the same encrypted keys as the cluster's VPN")
      (is (
        lib.elem 51820 m.networking.firewall.allowedUDPPorts
        && m.boot.kernel.sysctl."net.ipv4.ip_forward" == 1
      ) "its port is open, and it forwards")
      (is (
        !(master labs.default).networking.wg-quick.interfaces ? wg0
      ) "not with Kubernetes (the cluster runs the VPN)")
      (is
        (
          lib.hasInfix "iptables -N NIXLAB-WG-PEERS 2>/dev/null || iptables -F NIXLAB-WG-PEERS" up
          && lib.hasInfix "iptables -I FORWARD 1 -i wg0 -j NIXLAB-WG-PEERS" up
          && lib.hasInfix "iptables -X NIXLAB-WG-PEERS" down
          && !lib.hasInfix "-A FORWARD" up
        )
        "the peers' rules are a chain of their own, emptied whenever wg0 comes up (a demoted or removed peer loses its rules)"
      )
      (is (
        lib.hasInfix "-A NIXLAB-WG-PEERS -s 10.0.100.2/32 -j ACCEPT" up
        && !lib.hasInfix "-s 10.0.100.2/32 -d" up
      ) "admin (alice) reaches everything, whatever its allowedNetworks, as on Kubernetes")
      (is (
        lib.hasInfix "-A NIXLAB-WG-PEERS -s 10.0.100.3/32 -d 192.168.1.0/24 -j ACCEPT" up
        && !lib.hasInfix "-A NIXLAB-WG-PEERS -s 10.0.100.3/32 -j ACCEPT" up
        && lib.hasInfix "-s 10.0.100.3/32 -d 192.168.1.0/24 -j ACCEPT\niptables -A NIXLAB-WG-PEERS -j DROP\n" up
      ) "family (bob) is forwarded only to its networks, the rest dropped")
      (is
        (
          m.networking.firewall.interfaces.wg0.allowedTCPPorts == [ 53 ]
          && lib.hasInfix "-i wg0 -s 10.0.100.2/32 -p tcp -m multiport --dports 80,443 -j nixos-fw-accept" fw
          && lib.hasInfix "-i wg0 -s 10.0.100.3/32 -d 192.168.1.0/24 -p tcp -m multiport --dports 80,443 -j nixos-fw-accept" fw
        )
        "the master's gateway: admins, and others only at an address in their networks (not 80/443 for every peer)"
      )
      (is (
        (k8sVars {
          kubernetes.enable = false;
          pihole.enable = true;
        }).vpn.dns == "10.0.100.1"
        &&
          (k8sVars {
            kubernetes.enable = false;
            pihole.enable = false;
          }).vpn.dns == baseVars.upstreamDns
        && (k8sVars { }).vpn.dns == baseVars.piholeIp
      ) "VPN clients' DNS natively: the master's Pi-hole at the VPN address, else upstreamDns")
      (is (lib.hasInfix "-s 10.0.100.3/32 -d 10.0.100.1 -p udp --dport 53 -j ACCEPT" up) "restricted peers reach their DNS server (here the master's Pi-hole, at the VPN address)")
    ];

  # The VPN server's address, and its pod without the Caddy proxy.
  vpn = expect "vpn" [
    (is (lib.hasInfix "10.8.0.1/24" (builtins.toJSON labs.custom-network.nixidyEnv.config.applications.wireguard.resources)) "the VPN server takes .1 of vpn.subnet")
    # (The local-storage lab: without Longhorn, whose UI is VPN-only
    # without single sign-on, platform/core/web-uis.nix.)
    (is
      (
        !lib.hasInfix "caddy" (
          builtins.toJSON labs.local-storage.nixidyEnv.config.applications.wireguard.resources
        )
      )
      "without single sign-on or vpn apps (nor VPN-only web UIs), the VPN pod runs without the Caddy proxy"
    )
    (is (lib.hasInfix "caddy" (builtins.toJSON labs.default.nixidyEnv.config.applications.wireguard.resources)) "with Longhorn's UI VPN-only (no single sign-on), it runs the Caddy proxy")
  ];
}
