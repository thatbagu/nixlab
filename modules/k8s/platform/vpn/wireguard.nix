# The VPN pod's WireGuard: the server config (wg0.conf, a template its init
# container fills in with the keys), the users' client configs and the
# container. Who the peers are and what their configs say is the VPN's
# (core/vpn/), the same natively.
{
  lib,
  vars,
  vpn,
  firewall,
}:

let
  inherit (import ../../../../lib/images.nix { inherit lib; }) images;
  coreVpn = import ../../../core/vpn { inherit lib; };
in
rec {
  # Generate WireGuard server configuration (its peers: setupScript adds
  # them, each only with a valid key)
  serverConfig = ''
    [Interface]
    Address = ${vars.vpn.serverIp}/24
    ListenPort = ${toString vpn.port}
    PrivateKey = __SERVER_PRIVATE_KEY__

  ''
  + firewall.rules;

  # Each user's client config (keys and endpoint as placeholders setupScript
  # fills in), by name.
  clientConfigs = lib.mapAttrs (_: coreVpn.clientConfig) vpn.clients;

  # The init container's script: wg0.conf from the template and the keys in
  # wireguard-secrets. A peer whose key isn't there (yet: Argo CD syncs this
  # app and nixlab-secrets independently) or isn't a WireGuard key is left
  # out, loudly, and the others work: with an empty or broken PublicKey
  # wg-quick refuses the whole file, and wg0 stays down for everyone while
  # the pod shows Running. Without the server's own key there's no VPN:
  # that fails the pod.
  setupScript = ''
    # Fail the pod on any error: a half-written config looks like a
    # working VPN that never comes up.
    set -e

    # Copy template to the config directory (a fresh volume doesn't
    # have wg_confs yet).
    mkdir -p /config/wg_confs
    conf=/config/wg_confs/wg0.conf
    cp /config-template/wg0.conf.template "$conf"

    # A key from wireguard-secrets, if it's there and a WireGuard key (44
    # characters of base64). Read into a variable first: in
    # sed "s|..|$(cat ..)|" a failing cat doesn't fail the line.
    key() {
      k=$(cat "/secrets/$1" 2>/dev/null) || return 1
      printf '%s' "$k" | grep -Eqx '[A-Za-z0-9+/]{43}=' || return 1
      printf '%s' "$k"
    }

    if ! server_key=$(key server-private-key); then
      echo "ERROR: wireguard-secrets has no valid server-private-key: no VPN without it." >&2
      exit 1
    fi
    sed -i "s|__SERVER_PRIVATE_KEY__|$server_key|" "$conf"

    # Each user's peer: name, its key in wireguard-secrets, address.
    peers=0 missing=0
    peer() {
      if k=$(key "$2"); then
        printf '\n[Peer]\nPublicKey = %s\nAllowedIPs = %s/32\n' "$k" "$3" >> "$conf"
        peers=$((peers + 1))
      else
        echo "WARNING: VPN user $1 left out: wireguard-secrets has no valid key $2 (yet?). The other users work; restart the pod once it's there." >&2
        missing=$((missing + 1))
      fi
    }
    ${lib.concatStringsSep "\n" (
      map (
        u:
        "peer ${
          lib.escapeShellArgs [
            u.name
            u.key.key
            u.address
          ]
        }"
      ) vpn.users
    )}

    # For client configs, replace server public key and endpoint
    SERVER_PUBLIC_KEY=$(cat /secrets/server-public-key)
    WG_ENDPOINT=$(cat /secrets/wg-server-endpoint)

    # Replace placeholders in all client config files
    for file in /config-template/*; do
      if [[ $file != *.template ]]; then
        filename=$(basename "$file")
        cp "$file" "/config/$filename"
        sed -i "s|__SERVER_PUBLIC_KEY__|$SERVER_PUBLIC_KEY|g" "/config/$filename"
        sed -i "s|__WG_SERVER_ENDPOINT__|$WG_ENDPOINT|g" "/config/$filename"
      fi
    done

    # Set proper permissions
    chmod 600 "$conf"

    echo "WireGuard config ready with $peers users ($missing left out)"
  '';

  # The init container, writing wg0.conf.
  initContainer = {
    name = "setup-config";
    image = images.alpine;
    command = [
      "/bin/sh"
      "-c"
    ];
    args = [ setupScript ];
    volumeMounts = [
      {
        name = "config-template";
        mountPath = "/config-template";
      }
      {
        name = "wireguard-data";
        mountPath = "/config";
      }
      {
        name = "wireguard-secrets";
        mountPath = "/secrets";
      }
    ];
  };

  container = {
    name = "wireguard";
    # Pinned to a digest so the image can't change without a commit.
    image = images.wireguard;
    # Pinned by digest; also covers digest-stripped references (offline tests).
    imagePullPolicy = "IfNotPresent";
    env = [
      {
        name = "PUID";
        value = "1000";
      }
      {
        name = "PGID";
        value = "1000";
      }
      {
        name = "TZ";
        value = "UTC";
      }
      {
        name = "SERVERURL";
        value = "auto";
      }
      {
        name = "SERVERPORT";
        value = toString vpn.port;
      }
      {
        name = "PEERDNS";
        value = vars.vpn.dns;
      }
      {
        name = "INTERNAL_SUBNET";
        value = vars.vpn.network;
      }
      {
        name = "ALLOWEDIPS";
        value = "0.0.0.0/0";
      }
      # Enable IP forwarding and NAT
      {
        name = "LOG_CONFS";
        value = "true";
      }
    ];
    ports = [
      {
        name = "wireguard";
        containerPort = vpn.port;
        protocol = "UDP";
      }
    ];
    resources = {
      requests = {
        cpu = "100m";
        memory = "128Mi";
      };
      limits = {
        cpu = "500m";
        memory = "256Mi";
      };
    };
    volumeMounts = [
      {
        name = "wireguard-data";
        mountPath = "/config";
      }
      {
        name = "lib-modules";
        mountPath = "/lib/modules";
        readOnly = true;
      }
    ];
    securityContext = {
      capabilities = {
        add = [
          "NET_ADMIN"
          "SYS_MODULE"
        ];
      };
      privileged = true;
    };
  };
}
