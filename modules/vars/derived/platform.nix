# Platform-level settings nixlab derives: node placement, layer switches,
# namespaces, profile, k3s tuning. Split from the old
# modules/vars/derived.nix (see default.nix).
{
  lib,
  config,
  nixlab,
  ...
}:

let
  common = import ./common.nix { inherit lib config nixlab; };
  inherit (common)
    value
    function
    bool
    str
    nullStr
    raw
    types
    d
    nodesLib
    withoutNulls
    coreServices
    coreOn
    coreNodeOf
    theSingleNode
    ;
in
{
  options._nixlab.derived = {
    # Settings, as the modules read them.
    domain = str "domain.";
    upstreamDns = str "upstreamDns.";
    wireguardUsers = raw "wireguardUsers (unset settings left out).";
    gitRepository = str "gitRepository: the repository Argo CD or Flux syncs from.";
    renderedBranch = str "renderedBranch: CI renders the manifests into it.";
    single = bool "profile = \"single\": the whole platform on one machine (docs/single-node.md). Longhorn, MetalLB and Argo CD are off by default, every service is on the node's address.";
    singleNode = raw "With profile = \"single\" and one node: that node (unset settings left out), else null.";
    kube = bool "Kubernetes runs (kubernetes.enable): without it, no layer does.";
    nativeVpn = bool "The VPN runs natively on the master, without Kubernetes (modules/nixos/native/vpn).";
    # The platform's layers: with all of them off, nixlab is k3s on NixOS.
    layers = {
      gitops = bool "Argo CD or Flux deploys from the rendered branch (off: k3s applies the manifests itself).";
      metallb = bool "MetalLB (off: k3s' built-in service load balancer, or Cilium's).";
      ingress = bool "The gateway (Gateway API).";
      certManager = bool "cert-manager: TLS certificates.";
      longhorn = bool "Longhorn (off: k3s' local-path storage).";
      pihole = bool "Pi-hole: LAN DNS (off: the VPN uses upstreamDns).";
      vpn = bool "WireGuard.";
    };
    isNode = function types.bool "Whether a setting naming a node (nas.node, ups.node, tailscale.routers) names one: its key in nodes, or its hostname.";
    k3s = {
      stableNodePasswords = bool "Workers present the k3s token as their node password, so the server still accepts a reinstalled worker.";
      leaderElection = value (types.nullOr (types.attrsOf types.str)) "Longer control-plane leader election: { leaseDuration; renewDeadline; }.";
      deadNodeTolerationSeconds = value types.ints.unsigned "How long pods stay on a node that stopped answering.";
    };
    namespaces = value (types.attrsOf types.str) "The platform's namespaces.";
    # Without Kubernetes, where each core service runs (gateway.node,
    # pihole.node, vpn.node, monitoring.node; default the first master):
    # its node's hostname and fixed address, both null when it doesn't run
    # (with Kubernetes, k3s schedules them).
    core = lib.genAttrs coreServices (service: {
      node = nullStr "The hostname of the node ${service} runs on, natively (null: it doesn't).";
      address = nullStr "That node's fixed address (nodes.<name>.address), if it has one.";
    });
    versions.pihole = str "Pi-hole's version.";
    defaultReplicas = value types.int "Replicas of the platform's own services.";
  };

  config._nixlab.derived = {
    inherit (config)
      domain
      upstreamDns
      gitRepository
      renderedBranch
      ;
    wireguardUsers = withoutNulls config.wireguardUsers;
    single = config.profile == "single";
    singleNode = if theSingleNode == null then null else withoutNulls theSingleNode;
    kube = config.kubernetes.enable;
    nativeVpn = !d.kube && config.vpn.enable;
    layers = lib.mapAttrs (_: on: on && d.kube) {
      gitops = config.gitops.enable;
      metallb = config.metallb.enable;
      ingress = config.ingress.enable;
      certManager = config.certManager.enable;
      longhorn = config.longhorn.enable;
      pihole = config.pihole.enable;
      vpn = config.vpn.enable;
    };
    isNode = nodesLib.isNode config;
    k3s = {
      inherit (config.k3s) stableNodePasswords leaderElection deadNodeTolerationSeconds;
    };
    namespaces = {
      dns = "dns-system";
      pihole = "pihole-system";
      adguard = "adguard-system";
      technitium = "technitium-system";
      gateway = "gateway-system";
      metallb = "metallb-system";
      longhorn = "longhorn-system";
      wireguard = "wireguard-system";
      signalProxy = "signal-proxy";
      telegramProxy = "telegram-proxy";
      statusPage = "status";
      monitoring = "monitoring";
      # Authelia (core/sso/providers/authelia/, contract.nix standalone =
      # true): its own, not "-system" (nixlab.webApp's default for a
      # standalone app, namespace = name - unlike the core services above).
      authelia = "authelia";
      # Kanidm (core/sso/providers/kanidm/, contract.nix standalone = true):
      # the same reasoning as Authelia's.
      kanidm = "kanidm";
    };
    core = lib.genAttrs coreServices (
      service:
      let
        n = if !d.kube && coreOn.${service} then coreNodeOf service else null;
      in
      {
        node = n.hostname or null;
        address = n.address or null;
      }
    );
    # Its tag, from pins/default.nix.
    versions.pihole =
      let
        i = nixlab;
      in
      (i.imageParts i.images.pihole).version;
    defaultReplicas = 1;
  };

  # features.sso (its option: features.nix; its own value, not the rest's
  # "Kubernetes only", lib.mapAttrs there): Kubernetes, or natively with a
  # provider that can run there (core/sso/'s capabilities.native:
  # Authelia's, not Dex's).
  config._nixlab.derived.features.sso =
    config.sso.enable
    && (
      d.kube || nixlab.interfaces.modules.core-sso.providers.${config.sso.provider}.capabilities.native
    );
}
