# The settings of vars.nix, as typed options: what each one is, its type and
# its default. Users still write a plain attrset; mkNixlab evaluates it against
# these options, so a wrong type is reported with the option's name, unknown
# settings are pointed out, and docs/options/ is generated from here.
#
# The defaults are the ones the code falls back to (`userVars.x or default`).
# Sections accept settings not listed here (freeformType): they're documented
# in docs/configuration.md and typed here as they're migrated.
{
  lib,
  config,
  # The catalog's entries (yours included): each app's own settings
  # (modules/vars/default.nix passes them).
  nixlabCatalog,
  ...
}:

let
  single = config.profile == "single";
  kube = config.kubernetes.enable;
  # On with Kubernetes (the layers that run in it); off without it.
  withKube =
    description:
    mkOption {
      type = types.bool;
      default = kube;
      defaultText = literalExpression "kubernetes.enable";
      inherit description;
    };
  inherit (lib) mkOption types literalExpression;

  enable =
    description: default:
    mkOption {
      type = types.bool;
      inherit default description;
    };
  # A group of settings: typed where listed, open to the rest.
  section =
    description: options:
    mkOption {
      type = types.submodule {
        freeformType = types.attrsOf types.anything;
        inherit options;
      };
      default = { };
      inherit description;
    };
  str =
    description: default:
    mkOption {
      type = types.str;
      inherit default description;
    };
  nullStr =
    description:
    mkOption {
      type = types.nullOr types.str;
      default = null;
      inherit description;
    };

  # Who can reach an app or page (docs: Adding Apps, "Who can reach an app").
  exposureType = types.enum [
    "public"
    "lan"
    "vpn"
    "none"
  ];

  node = types.submodule {
    freeformType = types.attrsOf types.anything;
    options = {
      hostname = mkOption {
        type = types.str;
        description = "The node's hostname: hosts/<hostname>/hardware-configuration.nix.";
      };
      master = enable "Runs the control plane (k3s server and etcd). One master, or three for high availability." false;
      disk = mkOption {
        type = types.str;
        description = "The disk nixlab installs on (erased), e.g. /dev/nvme0n1.";
      };
      tags = mkOption {
        type = types.listOf types.str;
        default = [ ];
        description = "Colmena tags, for deploying to a group of nodes.";
      };
      address = mkOption {
        type = types.nullOr types.str;
        default = null;
        description = "A fixed IP (DHCP reservation): deploys and joins without mDNS. Needed with profile = \"single\".";
      };
      system = mkOption {
        type = types.enum [
          "x86_64-linux"
          "aarch64-linux"
        ];
        default = "x86_64-linux";
        description = "The node's platform (aarch64-linux for a Raspberry Pi 4/5).";
      };
      encrypt = enable "Encrypt the disk, unlocked by the TPM (docs: Encryption at Rest). Only at install." false;
    };
  };
in
{
  options = {
    username = mkOption {
      type = types.str;
      description = "Your Linux user on every node.";
    };
    timezone = str "Every node's timezone (timedatectl list-timezones)." "UTC";
    clusterSshKey = mkOption {
      type = types.str;
      description = "The SSH public key that may log in to every node.";
    };

    nodes = mkOption {
      type = types.attrsOf node;
      default = { };
      description = "The machines, each one a node: one machine with profile = \"single\", otherwise masters and workers.";
    };

    profile = mkOption {
      type = types.enum [
        "cluster"
        "single"
      ];
      default = "cluster";
      description = "\"cluster\" (several machines) or \"single\" (everything on one machine: no Longhorn, MetalLB or Argo CD by default).";
    };

    kubernetes =
      section
        "Kubernetes (k3s) on the nodes. Off: every app runs natively, behind a gateway on the master (docs: Without Kubernetes)."
        {
          enable = enable "Run k3s and the platform's Kubernetes layers." true;
        };

    domain = mkOption {
      type = types.str;
      description = "Your domain: apps are at https://<app>.<domain>. With Cloudflare, a domain it manages.";
    };

    overrides = mkOption {
      type = types.attrsOf types.anything;
      default = { };
      description = "Your changes to nixlab's own apps and nodes, over nixlab's values: overrides.<app>.values (its Helm values), overrides.<app>.releases.<release>, overrides.nixos (every node's NixOS settings). Docs: Configuration, Changing nixlab's apps.";
    };

    apps =
      let
        # Every app's settings, besides its own.
        appOptions = {
          enable = enable "Run this catalog app." false;
          host = nullStr "Where it's reached (default <name>.<domain>).";
          node = nullStr "The node it runs on, by hostname (default: natively, the first master; on Kubernetes, wherever it's scheduled).";
          runtime = mkOption {
            type = types.nullOr (
              types.enum [
                "native"
                "kubernetes"
              ]
            );
            default = null;
            description = "How it runs: \"kubernetes\" (a pod, with failover and replicated storage) or \"native\" (its NixOS module on a node). Default: kubernetes when the lab runs k3s (kubernetes.enable), else native.";
          };
          native = mkOption {
            type = types.attrsOf types.anything;
            default = { };
            description = "Your NixOS settings for the app, over its entry's native side (e.g. services.vaultwarden.config.SMTP_HOST): when it runs natively, and on Kubernetes when its NixOS module is translated into an image (the catalog's Runs column). Warned about when it runs on a Kubernetes side of its own (a chart or an image), where it doesn't apply.";
          };
          exposure = mkOption {
            type = types.nullOr exposureType;
            default = null;
            description = "Who can reach it: \"public\" (anyone; a public DNS record with Cloudflare), \"lan\" (your LAN and the VPN, by client address), \"vpn\" (only VPN users, through the VPN: needs vpn.enable), \"none\" (no route). Default: the catalog entry's (most are \"lan\"), or \"public\" for a host under one of edge.domains.";
          };
          vpnGroups = mkOption {
            type = types.nullOr (types.listOf types.str);
            default = null;
            example = [ "family" ];
            description = "With exposure = \"vpn\": only the users of these VPN groups (wireguardUsers.<name>.group) get in, everyone else gets 403. Default: every VPN user.";
          };
          auth = mkOption {
            type = types.bool;
            default = false;
            description = "A login page in front of the app (vars.nix auth: only people in auth.allowedEmails get in). Kubernetes only. For apps with a login of their own, and not for apps reached by other clients than a browser (e.g. Forgejo: git over HTTPS couldn't get through).";
          };
          sso = mkOption {
            type = types.nullOr types.bool;
            default = null;
            description = "Single sign-on for the app, for those with an SSO column in the catalog (docs: SSO): its OIDC client registered with Dex and its login set up. Default: on with sso.enable, on Kubernetes. false: off.";
          };
          kubernetes = mkOption {
            type = types.attrsOf types.anything;
            default = { };
            description = "Your settings for the app's Kubernetes side of its own (the catalog's Runs column), over its entry's: Helm values for a chart; for an image, nixlab.webApp arguments (env, args, resources, ...). Merged, lists replaced. Warned about when it runs natively, or has no Kubernetes side of its own, where it doesn't apply.";
          };
        };
        app = types.submodule { options = appOptions; };
      in
      mkOption {
        # The catalog's apps: each its own settings (its entry's `settings`,
        # typed, with their defaults) besides these. Unknown ones are still
        # accepted here (mkNixlab names them, the catalog doesn't have them).
        type = types.submodule {
          freeformType = types.attrsOf app;
          options = lib.mapAttrs (
            name: e:
            mkOption {
              type = types.nullOr (
                types.submodule {
                  # (Its common settings are listed once, as apps.<name>.)
                  options = lib.mapAttrs (_: o: o // { visible = false; }) appOptions // e.settings or { };
                }
              );
              default = null;
              description = "${name} from the catalog: its own settings.";
            }
          ) nixlabCatalog;
        };
        default = { };
        description = "Apps from nixlab's catalog (docs: App Catalog), each on with apps.<name>.enable = true.";
      };

    cloudflare =
      section
        "Cloudflare: Let's Encrypt certificates, public DNS records and DDNS. Off: an internal certificate authority."
        {
          enable = enable "Use Cloudflare (needs cloudflare_token in the secrets)." true;
          publicIp = mkOption {
            type = types.nullOr types.str;
            default = null;
            example = "203.0.113.7";
            description = "Your static public IP: the DNS records point there (no lookups). Null: DDNS follows your public IP.";
          };
          ddns =
            section
              "Keeping the public DNS records (vpn.<domain>, the proxies', your ddns.records) at your public IP."
              {
                enable = enable "Keep them (every 5 minutes, or hourly with publicIp). Off: you manage the records yourself." true;
              };
        };

    gitops = section "How the manifests reach the cluster." {
      enable = mkOption {
        type = types.bool;
        default = !single && kube;
        defaultText = literalExpression ''profile != "single"'';
        description = "A GitOps controller deploys from the rendered branch. Off: k3s applies nixlab's manifests itself.";
      };
      engine = mkOption {
        type = types.enum [
          "argocd"
          "flux"
        ];
        default = "argocd";
        description = "The GitOps controller: Argo CD (with its web UI) or Flux (lighter, no UI).";
      };
    };

    metallb = section "MetalLB: fixed LAN addresses for services." {
      enable = mkOption {
        type = types.bool;
        default = !single && kube && config.network.stack != "cilium";
        defaultText = literalExpression ''profile != "single" && kubernetes.enable && network.stack != "cilium"'';
        description = "Off: k3s' own load balancer (or Cilium's, with network.stack = \"cilium\"), on the nodes' addresses.";
      };
    };
    longhorn = section "Longhorn: volumes replicated across nodes." {
      enable = mkOption {
        type = types.bool;
        default = !single && kube;
        defaultText = literalExpression ''profile != "single" && kubernetes.enable'';
        description = "Off: k3s' local-path storage (a volume lives on one node).";
      };
    };
    ingress = section "The gateway (Gateway API): https://<app>.<domain>." {
      enable = withKube "Route apps through the gateway.";
      implementation = mkOption {
        type = types.enum [
          "traefik"
          "cilium"
        ];
        default = "traefik";
        description = "What serves the Gateway API: Traefik, or Cilium's own gateway (needs network.stack = \"cilium\"; not with the edge proxy). See modules/k8s/backends/ingress/.";
      };
    };
    network = section "The pod network and how services get LAN addresses." {
      stack = mkOption {
        type = types.enum [
          "flannel"
          "cilium"
        ];
        default = "flannel";
        description = "The network stack: flannel with MetalLB, or Cilium (eBPF: replaces kube-proxy, enforces network policy, gives services their addresses itself; needs the first master's address). See modules/k8s/backends/network/.";
      };
    };
    certManager = section "cert-manager: TLS certificates." {
      enable = withKube "Issue certificates (Let's Encrypt with Cloudflare, otherwise an internal CA).";
    };
    pihole = section "Pi-hole: LAN DNS with ad blocking." {
      enable = withKube "Run Pi-hole (off: VPN clients use upstreamDns).";
    };
    vpn = section "The WireGuard VPN." {
      enable = withKube "Run the VPN.";
      subnet = str "The VPN's own addresses, a /24: the server is .1, users get .2 to .254." "10.0.100.0/24";
    };
    wireguardUsers = mkOption {
      type = types.attrsOf (types.attrsOf types.anything);
      default = { };
      description = "VPN users: ip, group, publicKeySecret, allowedIPs, enabled, and ssoUser (the identity single sign-on gives them, default their name: several devices of one person share it) (docs: WireGuard).";
    };

    lan = section "Your home network." {
      subnet = str "The LAN, e.g. for the VPN's \"family\" group." "192.168.1.0/24";
    };
    upstreamDns = str "The DNS server behind Pi-hole, usually your router." "192.168.1.1";
    metallbPool = str "MetalLB's address pool: in your LAN, outside your DHCP range." "";
    piholeIp = nullStr "Pi-hole's address (from the MetalLB pool).";
    wireguardIp = nullStr "The VPN's address (from the MetalLB pool).";
    nginxIp = nullStr "The gateway's address (from the MetalLB pool): every app's HTTPS.";
    lanGatewayIp = nullStr "With Cilium's gateway (ingress.implementation = \"cilium\"): the address of the second gateway that serves the lan apps (exposure = \"lan\"), only to your LAN and the VPN. From the pool, and not forwarded by your router.";

    gitRepository = mkOption {
      type = types.str;
      description = "This repository's URL: CI renders the manifests into renderedBranch, which the cluster syncs from.";
    };
    renderedBranch = str "The branch the rendered manifests are committed to." "k8s-rendered";

    auth =
      section "Logging in to apps with auth = true, at https://login.<domain> (docs: Adding Apps)."
        {
          provider = mkOption {
            type = types.enum [
              "github"
              "google"
              "oidc"
            ];
            default = "github";
            description = "Who people log in with.";
          };
          oidcIssuer = mkOption {
            type = types.str;
            default = "";
            example = "https://accounts.example.com";
            description = "provider = \"oidc\": the provider's issuer URL.";
          };
          allowedEmails = mkOption {
            type = types.listOf types.str;
            default = [ ];
            example = [ "you@example.com" ];
            description = "Who may get in, by the email their provider vouches for.";
          };
        };
    statusPage =
      section
        "A status page at status.<domain>: a monitor per app, made from your apps (docs: Adding Apps)."
        {
          enable = enable "Run the status page (Gatus)." false;
          exposure = mkOption {
            type = exposureType;
            default = "lan";
            description = "Who can reach it: \"lan\" (your LAN and the VPN), \"public\" (anyone), \"vpn\" (only VPN users) or \"none\" (no route).";
          };
        };
    sso = section "Single sign-on (OIDC) at https://auth.<domain>, VPN-only (docs: SSO)." {
      enable = enable "Run single sign-on." false;
    };
    edge =
      section
        "The edge proxy: HAProxy in front of the gateway, sharing port 443 by TLS server name and forwarding TCP ports."
        {
          enable = enable "Run the edge proxy." false;
        };

    backups = section "Backups of the volumes (docs: Backups)." {
      enable = enable "Back up every Longhorn volume." false;
    };
    monitoring = section "Prometheus, Alertmanager and (full flavor) Grafana (docs: Monitoring)." {
      enable = enable "Run monitoring." false;
      flavor = mkOption {
        type = types.enum [
          "light"
          "full"
        ];
        default = "light";
        description = "\"light\" (Prometheus and Alertmanager, ~0.5 GB RAM) or \"full\" (adds the operator and Grafana, ~1.5 GB).";
      };
    };
    autoUpgrade = section "Upgrades of the nodes from gitRepository (docs: Updates)." {
      enable = enable "Upgrade the nodes from main of gitRepository." true;
      mode = mkOption {
        type = types.enum [
          "nightly"
          "continuous"
        ];
        default = "nightly";
        description = "nightly: every node upgrades at night, one after another. continuous: every node deploys each new commit to main within a minute (comin), and stays on its last good system if a deploy fails.";
      };
      pollSeconds = mkOption {
        type = types.ints.positive;
        default = 60;
        description = "continuous: how often each node checks main for a new commit.";
      };
      staggerSeconds = mkOption {
        type = types.ints.unsigned;
        default = 60;
        description = "continuous: each node deploys a new commit this much after the one before it, masters first (the nightly upgrade's order). 0: all at once.";
      };
    };
    binaryCache =
      section
        "A binary cache the nodes download their upgrades from, instead of building them (docs: Updates)."
        {
          url = mkOption {
            type = types.str;
            default = "";
            example = "https://mylab.cachix.org";
            description = "The cache's URL (empty: off). CI can push the nodes' builds there (CACHIX_NODE_CACHE).";
          };
          publicKey = mkOption {
            type = types.str;
            default = "";
            example = "mylab.cachix.org-1:AbC...=";
            description = "The cache's signing key: nodes only trust what it signed.";
          };
        };

    nas = section "File shares on one node's disks (docs: NAS)." {
      enable = enable "Run the NAS." false;
    };
    ups = section "A UPS on one node: clean shutdown on a power cut (docs: Power)." {
      enable = enable "Watch the UPS." false;
    };
    tailscale = section "Remote access through Tailscale (docs: Remote Access)." {
      enable = enable "Join the tailnet." false;
    };
    tunnel =
      section
        "A tunnel to a VPS you rent, for a lab behind CGNAT: the VPS's ports 443 and 80 reach your gateway (docs: Remote Access)."
        {
          enable = enable "Run the tunnel's client on the master." false;
          server = mkOption {
            type = types.str;
            default = "";
            example = "vps.example.com:2333";
            description = "The VPS's address and the tunnel's control port (its NixOS config: nixlab.nixosModules.tunnel-server).";
          };
        };
    diskEncryption = section "Disk encryption settings (docs: Encryption at Rest)." { };
    k3s = section "k3s tuning (docs: Configuration, k3s)." {
      stableNodePasswords = enable "Reinstalled workers rejoin with the same node password (new clusters only)." false;
    };
  };
}
