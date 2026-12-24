# The settings of vars.nix, as typed options: what each one is, its type and
# its default. Users still write a plain attrset; mkNixlab evaluates it against
# these options, so a wrong type is reported with the option's name, unknown
# settings are pointed out, and docs/options/ is generated from here.
#
# Every setting the code reads is declared here, with its one default (the
# code reads the typed value, never a default of its own). Sections take only
# the settings listed: any other one is a mistake (with a "did you mean"), not
# silently ignored. What's open on purpose: overrides and apps.<name>.kubernetes
# / .native (Helm values, webApp arguments, NixOS settings: another tool's
# words), vpn.groups.<name> and sso.clients (checked in derived.nix).
{
  lib,
  config,
  # The catalog's entries (yours included): each app's own settings
  # (modules/vars/default.nix passes them).
  nixlabCatalog,
  # The shared library (lib/).
  nixlab,
  ...
}:

let
  inherit (nixlab) net names;
  nodesLib = nixlab.nodes;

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
  # A group that takes only the settings listed: any other one is a mistake
  # (with a "did you mean"), not silently ignored.
  section =
    description: options:
    mkOption {
      type = types.submodule { inherit options; };
      default = { };
      inherit description;
    };
  # A time of day in the nodes' time zone (timezone), HH:MM.
  timeOfDay =
    description: default:
    mkOption {
      type = types.strMatching "([01][0-9]|2[0-3]):[0-5][0-9]" // {
        description = "time of day, HH:MM (00:00 to 23:59)";
      };
      inherit default description;
    };
  str =
    description: default:
    mkOption {
      type = types.str;
      inherit default description;
    };
  count =
    description: default:
    mkOption {
      type = types.ints.unsigned;
      inherit default description;
    };
  days =
    description: default:
    mkOption {
      type = types.ints.positive;
      inherit default description;
    };
  nullStr =
    description:
    mkOption {
      type = types.nullOr types.str;
      default = null;
      inherit description;
    };

  # Without Kubernetes, the node a core service runs on (docs: Without
  # Kubernetes, Placing the core services). With Kubernetes, k3s schedules
  # it: setting one is a warning (modules/vars/default.nix).
  coreNode =
    what: role:
    mkOption {
      type = types.nullOr types.str;
      default = null;
      defaultText = literalExpression "the first master (by hostname)";
      example = "worker1";
      description = "Without Kubernetes: the node that runs ${what}, by its key in nodes or its hostname (default: the first master). ${role} Ignored with Kubernetes (k3s schedules it), with a warning.";
    };

  # A string the type checks, described by what it must look like.
  checkedStr =
    description: check:
    types.addCheck types.str check
    // {
      inherit description;
    };
  ipv4 = checkedStr "IPv4 address (like 192.168.1.10)" net.isIPv4;
  nullIPv4 =
    description:
    mkOption {
      type = types.nullOr ipv4;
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

  # A platform web UI's route (docs: Services, "The platform's web UIs"):
  # `what` at https://<host>.<domain>, on Kubernetes. `unauthenticated`: it
  # has no login of its own (Longhorn, Prometheus, Alertmanager), so it gets
  # nixlab's login (sso.enable) and is never public without it
  # (modules/vars/derived.nix webUis).
  webUi =
    {
      what,
      host,
      unauthenticated,
    }:
    section
      "${what} at https://${host}.<domain> (on Kubernetes; docs: Services, \"The platform's web UIs\")."
      (
        {
          enable = enable "Route it." true;
          exposure = mkOption {
            type = types.nullOr exposureType;
            default = null;
            description =
              "Who can reach it: \"lan\" (your LAN and the VPN), \"vpn\" (only VPN users), \"public\" (anyone) or \"none\" (no route). Default: "
              + (
                if unauthenticated then
                  "\"lan\" behind the login with single sign-on (sso.enable, with Traefik), otherwise \"vpn\" for the admin group (\"none\" without the VPN). Never \"public\" without the login: it has no login of its own."
                else
                  "\"lan\" (it has its own login); with the tunnel or Cilium's gateway without lanGatewayIp, \"vpn\" for the admin group (\"none\" without the VPN)."
              );
          };
          vpnGroups = mkOption {
            type = types.nullOr (types.listOf types.str);
            default = null;
            example = [ "admin" ];
            description = "With exposure = \"vpn\": only these VPN groups' users get in. Default: [ \"admin\" ].";
          };
        }
        // lib.optionalAttrs unauthenticated {
          login = mkOption {
            type = types.nullOr types.bool;
            default = null;
            description = "Behind nixlab's login (with exposure \"lan\" or \"public\"): single sign-on through Dex, letting in the admin group's VPN users (they log in over the VPN once; the session then works on your LAN too). Needs sso.enable and Traefik. Default: on when those are.";
          };
        }
      );

  node = types.submodule {
    options = {
      hostname = mkOption {
        type = types.str;
        description = "The node's hostname: hosts/<hostname>/hardware-configuration.nix.";
      };
      master = enable "Runs the control plane (k3s server and etcd). One master, or three for high availability." false;
      disk = mkOption {
        type = checkedStr "device path (like /dev/sda or /dev/nvme0n1: lsblk lists them)" (
          lib.hasPrefix "/dev/"
        );
        description = "The disk nixlab installs on (erased), e.g. /dev/nvme0n1.";
      };
      tags = mkOption {
        type = types.listOf types.str;
        default = [ ];
        description = "Colmena tags, for deploying to a group of nodes.";
      };
      address = mkOption {
        type = types.nullOr ipv4;
        default = null;
        description = "A fixed IP (DHCP reservation): deploys and joins without mDNS. Needed with profile = \"single\".";
      };
      clusterInit = enable "On one master of several: the one that has the cluster, which the others join (default: the first master by hostname)." false;
      wakeOnLan = mkOption {
        type = types.nullOr (
          types.submodule {
            options = {
              interface = mkOption {
                type = types.str;
                example = "enp1s0";
                description = "The network card's interface on the node (ip link lists them), set up to wake on a packet.";
              };
              mac = mkOption {
                type = checkedStr "MAC address (like aa:bb:cc:dd:ee:ff)" net.isMac;
                description = "The network card's MAC address.";
              };
            };
          }
        );
        default = null;
        description = "Wake the node over the network after a power cut: its network card's interface and MAC address (docs: Power).";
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
    timezone = mkOption {
      type = checkedStr "time zone (Region/City like \"Europe/Berlin\", or UTC: timedatectl list-timezones lists them)" names.isTimeZone;
      default = "UTC";
      description = "Every node's timezone (timedatectl list-timezones).";
    };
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

    acmeEmail = mkOption {
      type = types.nullOr types.str;
      default = null;
      example = "you@example.org";
      description = "Without Kubernetes, with Cloudflare: the email of the gateway's Let's Encrypt account. Null: admin@<domain>.";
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
          fresh = mkOption {
            type = types.nullOr types.bool;
            default = null;
            description = "Switching its runtime doesn't carry its data: each side starts with what it has (its data on the other side stays). Needed to switch an entry whose data can't be carried (move.enable = false); quiets the warning for an app without per-app backups. Default: false (with per-app backups to S3, the side it leaves hands its data over and the side it reaches takes it before the app starts: docs, Switching an app between Kubernetes and native).";
          };
          keepOldData = mkOption {
            type = types.nullOr types.bool;
            default = null;
            description = "When its runtime changes, keep the data on the side it left (and, when it comes back, set it aside in .nixlab-retired-<id>/ next to the data it gets). false: the side it left deletes it once the other side has taken it over. Default: true.";
          };
          handover = mkOption {
            type = types.nullOr (types.attrsOf types.anything);
            default = null;
            example = lib.literalExpression ''{ volumes.config.exclude = [ "cache" ]; }'';
            description = "What its data needs when its runtime changes, over its entry's (the catalog's catalog/handover/<name>.nix): volumes.<volume>.subPath / owner / exclude ({ native; kubernetes; } for the first two), convert, move = { enable = false; reason; }, a chart's claims.<volume>. Docs: Switching an app between Kubernetes and native.";
          };
          native = mkOption {
            type = types.attrsOf types.anything;
            default = { };
            description = "Your NixOS settings for the app, over its entry's native side (e.g. services.vaultwarden.config.SMTP_HOST): when it runs natively, and on Kubernetes in its NixOS image (apps.<name>.nixosImage). Warned about when it runs on a Kubernetes side of its own (a chart or an image), where it doesn't apply.";
          };
          nixosImage = mkOption {
            type = types.bool;
            default = false;
            description = "For an app without a Kubernetes deployment of its own (no chart or image: the catalog's Runs column says \"NixOS image\"): allow it on Kubernetes as a NixOS image, its NixOS configuration booted under systemd in a pod (built on your nodes, its data at the same paths as natively). Without it such an app can't run on Kubernetes: set runtime = \"native\", or this. Ignored (warned about) for an app with a Kubernetes side of its own.";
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
            description = "A login page in front of the app (vars.nix auth: only people in auth.allowedEmails get in), on Kubernetes or natively. For apps with a login of their own, and not for apps reached by other clients than a browser (e.g. Forgejo: git over HTTPS couldn't get through).";
          };
          allowFrom = mkOption {
            type = types.nullOr (types.listOf types.str);
            default = null;
            example = [ "homepage" ];
            description = "On Kubernetes: the apps (or namespaces) whose pods may connect to this app, besides the gateway, the VPN, the status page and monitoring (apps are isolated from each other: networkPolicies). An unknown name is an error. Default: none.";
          };
          calls = mkOption {
            type = types.nullOr (types.listOf types.str);
            default = null;
            example = [ "postgres" ];
            description = "On Kubernetes: the apps this app connects to; each of them lets it in (as if it named this app in its allowFrom), so the dependency is written once, here. An unknown name is an error. Default: none.";
          };
          isolation = mkOption {
            type = types.nullOr types.bool;
            default = null;
            description = "On Kubernetes: false lets every pod in the cluster connect to the app's namespace (no isolation), for an app that something unusual must reach. Default: isolated (networkPolicies.enable).";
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
            type = types.nullOr ipv4;
            default = null;
            example = "203.0.113.7";
            description = "Your static public IP: the DNS records point there (no lookups). Null: DDNS follows your public IP.";
          };
          ddns =
            section
              "Keeping the public DNS records (vpn.<domain>, the proxies', your ddns.records) at your public IP."
              {
                enable = enable "Keep them (every 5 minutes, or hourly with publicIp). Off: you manage the records yourself." true;
                records = mkOption {
                  type = types.listOf (
                    types.submodule {
                      options = {
                        name = mkOption {
                          type = types.str;
                          description = "The record's name, e.g. home.example.org.";
                        };
                        proxied = enable "Through Cloudflare's proxy." false;
                        ip = mkOption {
                          type = types.nullOr types.str;
                          default = null;
                          description = "Pinned to this address (e.g. a VPS's), never moved to your public IP.";
                        };
                        zone = mkOption {
                          type = types.nullOr types.str;
                          default = null;
                          description = "Its Cloudflare zone. Default: domain for a name under it, else the name itself.";
                        };
                      };
                    }
                  );
                  default = [ ];
                  example = [ { name = "home.example.org"; } ];
                  description = "Your own records, besides nixlab's (one per name: yours win).";
                };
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
        # k8s/backends/gitops's engines.
        type = types.enum (lib.attrNames nixlab.interfaces.modules.gitops.engines);
        default = "argocd";
        description = "The GitOps controller: Argo CD (with its web UI) or Flux (lighter, no UI).";
      };
      ui = webUi {
        what = "Argo CD's web UI";
        host = "argocd";
        unauthenticated = false;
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
      autoUpdate = mkOption {
        type = types.bool;
        default = true;
        description = "With GitOps: the master applies a new Longhorn render (a chart bump, changed settings) by itself, every 10 minutes, but only when it's a safe step: a patch release or exactly one minor version up (never a major change or a downgrade), with every volume healthy or detached and no rebuild or engine upgrade running. Otherwise it holds and says why (the LonghornUpdateHeld alert after a day). Off: Longhorn changes wait for you to sync them (Argo CD's Sync, `flux resume kustomization longhorn`), as before.";
      };
      ui = webUi {
        what = "Longhorn's web UI (volumes and backups: it can delete them)";
        host = "longhorn";
        unauthenticated = true;
      };
    };
    gateway =
      section
        "Without Kubernetes: the gateway (Caddy), which serves every native app at https://<app>.<domain> (docs: Without Kubernetes)."
        {
          node = coreNode "the gateway (Caddy, with the status page, DDNS and the tunnel's client)" "Your router forwards 80 and 443 to it: a node set here needs its fixed address (nodes.<name>.address).";
        };
    ingress = section "The gateway (Gateway API): https://<app>.<domain>." {
      enable = withKube "Route apps through the gateway.";
      implementation = mkOption {
        # core/gateway/'s providers (its catalog-facing data; the
        # functional merge stays in modules/k8s/platform/core/gateway.nix).
        type = types.enum (lib.attrNames nixlab.interfaces.modules.core-gateway.providers);
        default = "traefik";
        description = "What serves the Gateway API: Traefik, or Cilium's own gateway (needs network.stack = \"cilium\"; not with the edge proxy). See modules/k8s/platform/core/gateway.nix.";
      };
    };
    network = section "The pod network and how services get LAN addresses." {
      stack = mkOption {
        # k8s/backends/network's stacks.
        type = types.enum (lib.attrNames nixlab.interfaces.modules.network.stacks);
        default = "flannel";
        description = "The network stack: flannel with MetalLB, or Cilium (eBPF: replaces kube-proxy, enforces network policy, gives services their addresses itself; needs the first master's address). See modules/k8s/backends/network/.";
      };
    };
    networkPolicies =
      section
        "Apps are isolated from each other: each app's namespace lets in only the gateway, the VPN (vpn apps), the status page, monitoring, its own pods and the apps it names in allowFrom (docs: Adding Apps, Isolation)."
        {
          enable = enable "Render the apps' NetworkPolicies (off: any pod in the cluster reaches any app)." true;
        };
    certManager = section "cert-manager: TLS certificates." {
      enable = withKube "Issue certificates (Let's Encrypt with Cloudflare, otherwise an internal CA).";
      caPage =
        section
          "With the internal CA (no Cloudflare), on Kubernetes: https://ca.<domain>, the CA's certificate to download (the certificate only, never a key) and how to trust it on your devices. `nixlab ca` fetches it too."
          {
            enable = enable "Serve the page." true;
            exposure = mkOption {
              type = types.nullOr exposureType;
              default = null;
              description = "Who can reach it: \"lan\", \"vpn\", \"public\" or \"none\". Default: \"lan\" (with the tunnel or Cilium's gateway without lanGatewayIp, \"vpn\"; \"none\" without the VPN).";
            };
          };
    };
    pihole = section "Pi-hole: LAN DNS with ad blocking." {
      enable = withKube "Run Pi-hole (off: VPN clients use upstreamDns).";
      node = coreNode "Pi-hole" "Your devices and VPN clients use it as their DNS server: it needs its fixed address (nodes.<name>.address).";
    };
    vpn = section "The WireGuard VPN." {
      enable = withKube "Run the VPN.";
      node = coreNode "WireGuard" "Your router forwards UDP 51820 to it: a node set here needs its fixed address (nodes.<name>.address). VPN-only apps need it on the gateway's node.";
      subnet = mkOption {
        type = checkedStr "/24 subnet (like \"10.0.100.0/24\")" (
          s: net.isNetwork s && (net.parseCidr s).prefixLength == 24
        );
        default = "10.0.100.0/24";
        description = "The VPN's own addresses, a /24: the server is .1, users get .2 to .254.";
      };
      groups = mkOption {
        type = types.attrsOf (types.attrsOf types.anything);
        default = { };
        example = {
          work.allowedNetworks = [ "192.168.1.0/24" ];
        };
        description = "VPN groups of your own, and changes to nixlab's (admin, family, friends, guests): allowedNetworks, ... (docs: WireGuard).";
      };
    };
    wireguardUsers = mkOption {
      type = types.attrsOf (
        # Only these settings: a misspelled one (enable for enabled) is a
        # mistake, not a user silently left out of the VPN.
        types.submodule {
          options = {
            ip = mkOption {
              type = types.str;
              description = "The user's VPN address: .2 to .254 of vpn.subnet (the server is .1), one per user.";
            };
            group = mkOption {
              type = types.nullOr types.str;
              default = null;
              description = "The user's VPN group: admin, family, friends, guests, or one of vpn.groups. Needed to connect.";
            };
            enabled = enable "Let the user connect." false;
            publicKeySecret = mkOption {
              type = types.nullOr types.str;
              default = null;
              example = "alice_wg_public_key";
              description = "The SOPS secret with the user's WireGuard public key (nixlab add-wg-user makes it). Needed to connect.";
            };
            allowedIPs = mkOption {
              type = types.nullOr types.str;
              default = null;
              example = "10.0.100.0/24, 192.168.1.250/32";
              description = "What the user's client routes through the VPN (its config's AllowedIPs; docs: WireGuard, Choosing AllowedIPs).";
            };
            description = mkOption {
              type = types.nullOr types.str;
              default = null;
              description = "A note on who this is.";
            };
            ssoUser = mkOption {
              type = types.nullOr (
                checkedStr "login name (lowercase letters, digits, '.', '_' and '-', starting with a letter or digit)" names.isLogin
              );
              default = null;
              description = "The identity single sign-on gives them (default: their name): several devices of one person share it.";
            };
          };
        }
      );
      default = { };
      description = "VPN users, by name (docs: WireGuard).";
    };

    lan = section "Your home network." {
      subnet = str "The LAN, e.g. for the VPN's \"family\" group." "192.168.1.0/24";
      restrictClusterPorts = enable "The ports the nodes use among themselves (the Kubernetes API, kubelet, flannel's VXLAN, MetalLB, NodePorts) answer only lan.subnet; SSH stays open. Recommended once lan.subnet is right (a wrong one cuts the nodes apart)." false;
    };
    dns =
      section
        "The lab's DNS server: which one runs (pihole.enable turns it on, pihole.node and piholeIp place it, whichever it is)."
        {
          provider = mkOption {
            # core/dns/'s providers.
            type = types.enum (lib.attrNames nixlab.interfaces.modules.core-dns.providers);
            default = "pihole";
            description = "Which DNS server: Pi-hole or AdGuard Home (a web UI, query log, routed names from ExternalDNS on Kubernetes) or Blocky (lighter, stateless, no UI: every name from the render) or Technitium DNS Server (a web UI and query log too, configured entirely through its own HTTP API). All four serve your routes, block Steven Black's list and forward the rest to upstreamDns. Switching is config only: edits made in Pi-hole's, AdGuard's or Technitium's UI and their query log don't carry over (docs/choices.md, DNS provider). See modules/core/dns/.";
          };
          dnssec = enable "Validate DNSSEC on upstream (forwarded) lookups. One meaning for every provider (core/dns/'s own `dnssec` capability, docs/choices.md): Pi-hole, AdGuard Home and Technitium DNS Server each map it to their own validation setting (dns.dnssec in pihole.toml, dns.enable_dnssec, dnssecValidation); Blocky has no DNSSEC validation support at all, so the setting has no effect with it. On by default for the three that can: turn it off only if upstreamDns itself doesn't fully support DNSSEC (EDNS, DS/DNSKEY) - a forwarder that doesn't will make every forwarded lookup SERVFAIL, not just signed ones (DNSSEC validation support, TechnitiumSoftware/DnsServer's own wiki: it validates independently even behind a forwarder, never just trusting its AD bit)." true;
        };
    upstreamDns = mkOption {
      # (Empty, the VPN's clients would get no DNS server without Pi-hole.)
      type = checkedStr "DNS server's address (like 192.168.1.1)" (s: s != "");
      default = "192.168.1.1";
      description = "The DNS server behind Pi-hole, usually your router (without Pi-hole, the VPN's).";
    };
    metallbPool = str "MetalLB's address pool: in your LAN, outside your DHCP range." "";
    piholeIp = nullIPv4 "Pi-hole's address (from the MetalLB pool).";
    wireguardIp = nullIPv4 "The VPN's address (from the MetalLB pool).";
    nginxIp = nullIPv4 "The gateway's address (from the MetalLB pool): every app's HTTPS.";
    lanGatewayIp = mkOption {
      type = types.nullOr ipv4;
      default = null;
      description = "With Cilium's gateway (ingress.implementation = \"cilium\"): the address of the second gateway that serves the lan apps (exposure = \"lan\"), only to your LAN and the VPN. From the pool, and not forwarded by your router.";
    };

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
    sso = section "Single sign-on (OIDC) at https://auth.<domain> (docs: SSO)." {
      enable = enable "Run single sign-on." false;
      provider = mkOption {
        # core/sso/'s providers.
        type = types.enum (lib.attrNames nixlab.interfaces.modules.core-sso.providers);
        default = "dex";
        description = "Which identity provider: Dex (automatic login over the VPN, no password, Kubernetes only) or Authelia (your own password and a second factor, MFA and passkeys; Kubernetes or native). Switching is config only (docs/choices.md, Login). See modules/core/sso/.";
      };
      clients = mkOption {
        type = types.listOf (types.attrsOf types.anything);
        default = [ ];
        example = [
          {
            id = "grafana";
            redirectURIs = [ "https://grafana.example.org/login/generic_oauth" ];
          }
        ];
        description = "OIDC clients of your own apps: { id; name ? id; redirectURIs; public ? false; namespace ? id; }. One that isn't public gets a generated secret, in the Secret sso-<id> (key client-secret) in its namespace.";
      };
    };
    edge =
      section
        "The edge proxy: HAProxy in front of the gateway, sharing port 443 by TLS server name and forwarding TCP ports."
        {
          enable = enable "Run the edge proxy." false;
          domains = mkOption {
            type = types.listOf types.str;
            default = [ ];
            example = [ "example.net" ];
            description = "More domains whose HTTPS goes to the gateway, with all their subdomains (besides domain). Apps under them are public by default.";
          };
          tcp = mkOption {
            type = types.attrsOf types.str;
            default = { };
            example = {
              "22" = "cv-tui.cv.svc.cluster.local:2222";
            };
            description = "Ports forwarded as raw TCP, each to a service's address and port.";
          };
        };

    backups = section "Backups of the volumes (docs: Backups)." {
      enable = enable "Back up every Longhorn volume." false;
      target = str "Where Longhorn backs up to: s3://<bucket>@<region>/<path> or nfs://<host>:/<path>." "";
      s3Endpoint = str "An S3-compatible service's endpoint for the target (empty: AWS)." "";
      schedule = str "When Longhorn backs up (cron, in the nodes' time zone)." "0 2 * * *";
      retain = count "How many backups of each volume Longhorn keeps." 14;
      dumpSchedule = str "When databases are dumped (pg_dump) for the backup (cron, in the nodes' time zone)." "30 1 * * *";
      offsite = section "A copy of an nfs:// target's backups in S3." {
        enable = enable "Copy the backups off-site." false;
        target = str "Where to: s3://<bucket>@<region>/<path>." "";
        s3Endpoint = str "An S3-compatible service's endpoint for it (empty: AWS)." "";
        schedule = str "When (cron, in the nodes' time zone)." "0 5 * * *";
      };
      appendOnly = enable "The cluster's S3 keys can't delete backups: create backup_s3_* without delete rights (docs: Backups), and old backups are pruned from the master, with a second key (backup_prune_s3_*) the cluster never gets. Needs an nfs:// target if Longhorn backs up (it prunes its own backups)." false;
      immutable =
        section "Object Lock on the bucket (docs: Backups): you turn it on when you create the bucket."
          {
            days = count "How long each object version is locked (0: no Object Lock). The off-site copy sets it on what it uploads; for the rest it's the bucket's default retention." 0;
          };
      etcd =
        section
          "The control plane's snapshots (k3s' etcd) to the S3 target (or the off-site one), under <path>/etcd. Masters with etcd only (not profile = \"single\": SQLite)."
          {
            enable = enable "Take them when backups (or per-app backups) go to S3." true;
            schedule = str "When (cron, in the nodes' time zone)." "0 */6 * * *";
            retain = count "How many snapshots of each master the bucket keeps." 28;
          };
      maintenance =
        section
          "The master's backup maintenance: checks the repositories (restic check), counts what's off-site, and with appendOnly prunes."
          {
            schedule = str "When (systemd calendar, in the nodes' time zone): after the nightly backups and upgrades." "*-*-* 07:00:00";
          };
      apps =
        section
          "Per-app backups: each app's volumes on their own, with restic, to the S3 target (or the off-site one). Independent of Longhorn's (backups.enable), so they work on one machine too."
          {
            enable = enable "Back up each app's volumes." false;
            schedule = str "When (cron, UTC: unlike the others, not the nodes' time zone)." "15 2 * * *";
            retain = section "Which backups are kept." {
              within = str "Every backup of this last stretch (a restore as of an earlier one the same day needs it)." "7d";
              daily = count "The newest of each of this many days." 7;
              weekly = count "Of weeks." 4;
              monthly = count "Of months." 6;
            };
            volumes = mkOption {
              type = types.listOf (
                types.strMatching "[a-z0-9-]+/[a-z0-9.-]+"
                // {
                  description = "<namespace>/<claim>";
                }
              );
              default = [ ];
              example = [ "media/jellyfin-config" ];
              description = "More volumes than the apps' own: <namespace>/<claim>.";
            };
          };
    };
    cleanup =
      section
        "What a removed app leaves behind: its volumes and backups. Unused namespaces nixlab made, and Pi-hole records of names no route has, go by themselves."
        {
          volumes =
            section
              "A removed app's volumes (Kubernetes): the OrphanedVolume alert names each one a day after its app went."
              {
                delete = enable "Delete them afterDays after their app went, each once a final per-app backup of it succeeded (backups.apps; without per-app backups, never). Off: you delete them (or keep one: kubectl annotate pvc <name> nixlab.dev/keep=true)." false;
                afterDays = days "How long a removed app's volume stays before it may be deleted." 14;
              };
          backups =
            section
              "A removed app's backups: its per-app restic repositories (backups.apps), Longhorn's backups of its deleted volumes (backups.enable). The RemovedAppBackups alert lists them."
              {
                delete = enable "Delete them once their newest backup is afterDays old (never with backups.immutable: Object Lock forbids it). Off: you delete them." false;
                afterDays = days "How old a removed app's newest backup is before its backups may be deleted." 30;
              };
        };
    monitoring = section "Prometheus, Alertmanager and (full flavor) Grafana (docs: Monitoring)." {
      enable = enable "Run monitoring." false;
      node = coreNode "Prometheus and Alertmanager" "It scrapes every node's exporters, which accept its address only.";
      flavor = mkOption {
        type = types.enum [
          "light"
          "full"
        ];
        default = "light";
        description = "\"light\" (Prometheus and Alertmanager, ~0.5 GB RAM) or \"full\" (adds the operator and Grafana, ~1.5 GB).";
      };
      prometheus.ui = webUi {
        what = "Prometheus' web UI (queries, targets, rules)";
        host = "prometheus";
        unauthenticated = true;
      };
      alertmanager.ui = webUi {
        what = "Alertmanager's web UI (alerts and silences: it can silence them)";
        host = "alertmanager";
        unauthenticated = true;
      };
      retention = str "How long Prometheus keeps metrics." "15d";
      storage = str "Prometheus' volume size." "20Gi";
      alerts = section "Where alerts go (docs: Monitoring)." {
        telegram = section "A Telegram chat." {
          enable = enable "Send alerts there." false;
          chatId = mkOption {
            # (Alertmanager takes a number only: a string would make it
            # refuse its whole configuration.)
            type = types.int;
            default = 0;
            example = 123456789;
            description = "The chat's ID, a number (a group's is negative). Needed with enable.";
          };
        };
        discord = section "A Discord channel (its webhook in the secrets)." {
          enable = enable "Send alerts there." false;
        };
        email = section "Email." {
          enable = enable "Send alerts there." false;
          to = str "To this address." "";
          from = str "From this address." "";
          smarthost = str "Through this SMTP server, host:port." "";
          username = str "Its login." "";
        };
        webhook = section "A webhook (its URL in the secrets)." {
          enable = enable "Send alerts there." false;
        };
        ntfy = section "An ntfy topic (its URL in the secrets)." {
          enable = enable "Send alerts there." false;
        };
        deadMansSwitch =
          section "A dead man's switch: an always-firing alert to a service that warns when it stops."
            {
              enable = enable "Send it." false;
            };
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
      time = timeOfDay "nightly: when the first node (a master) starts its upgrade, in the nodes' time zone (timezone)." "03:30";
      spacingMinutes = mkOption {
        type = types.ints.unsigned;
        default = 15;
        description = "nightly: each next node starts this much after the one before it (masters first, then by hostname): the n-th node at time + (n-1) × spacingMinutes. With Kubernetes, a node also waits for the ones before it to be done (waitMinutes).";
      };
      allowReboot = mkOption {
        type = types.bool;
        default = true;
        description = "nightly: a node whose upgrade changed its kernel or initrd reboots into it, inside rebootWindow. false: never; the node switches to the new system, and the new kernel runs from the next boot (yours).";
      };
      rebootWindow =
        section
          "nightly, with allowReboot: when a node whose upgrade needs a reboot (a new kernel or initrd) may reboot, in the nodes' time zone (timezone); with Kubernetes it drains itself first, only then. Outside the window the node neither switches nor reboots: the new system is installed for its next boot. An upgrade that needs no reboot switches whenever it runs. Strictly between lower and upper (a run at exactly lower is outside); across midnight when lower is later than upper (23:00 to 02:00). Set one of them and the other keeps its default."
          {
            lower = timeOfDay "The window's start (a reboot comes after it)." "03:00";
            upper = timeOfDay "The window's end (a reboot comes before it). Not the same as lower." "06:00";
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
      waitMinutes = mkOption {
        type = types.ints.positive;
        default = 120;
        description = "nightly, with Kubernetes: how long a node waits for the nodes before it to finish upgrading and be Ready again; after that it skips the night.";
      };
      drainMinutes = mkOption {
        type = types.ints.positive;
        default = 15;
        description = "nightly, with Kubernetes: how long a node may take to move its pods elsewhere before a reboot; if they haven't left by then, it doesn't reboot (the new system starts at its next boot).";
      };
      imageSwitch = mkOption {
        type = types.bool;
        default = true;
        description = "nightly, with Kubernetes: a node whose pod waits for a catalog app's NixOS image (built when the node switches: a newly enabled or changed app) switches to main by itself within a few minutes, without waiting for the night or for the nodes before it (but not while the rollout is held). It switches to all of main, not only the image: other pushed changes reach that node then too. It never reboots for it: a new kernel waits for the nightly reboot.";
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
      node = nullStr "The node with the NAS disks: its key in nodes, or its hostname.";
      pool = section "The ZFS pool on its disks." {
        name = str "The pool's name: mounted at /<name>, a folder per share." "tank";
        layout = str "single, mirror, raidz1 or raidz2." "mirror";
        disks = mkOption {
          type = types.listOf types.str;
          default = [ ];
          description = "Its disks (erased), by /dev/disk/by-id/.";
        };
      };
      users = mkOption {
        type = types.listOf types.str;
        default = [ ];
        description = "Who may use the shares: lowercase letters, digits and - (not root).";
      };
      shares = mkOption {
        type = types.attrsOf (
          types.submodule {
            options = {
              users = mkOption {
                type = types.listOf types.str;
                default = [ ];
                description = "Of nas.users, who may read and write it.";
              };
              readOnlyUsers = mkOption {
                type = types.listOf types.str;
                default = [ ];
                description = "Of nas.users, who may only read it.";
              };
              nfs = enable "Also export it over NFS: every machine on your LAN gets read and write access, without a password." false;
            };
          }
        );
        default = { };
        description = "The shares, by name.";
      };
      snapshots = section "How many automatic snapshots of the shares are kept." {
        hourly = count "Hourly ones." 24;
        daily = count "Daily ones." 30;
        monthly = count "Monthly ones." 6;
      };
    };
    ups = section "A UPS on one node: clean shutdown on a power cut (docs: Power)." {
      enable = enable "Watch the UPS." false;
      node = nullStr "The node it's plugged into: its key in nodes, or its hostname.";
      driver = str "NUT's driver for the UPS (NUT's hardware list names it): usbhid-ups covers most USB UPSes." "usbhid-ups";
      port = str "NUT's port for the driver (auto: find the USB UPS)." "auto";
      shutdownAtCharge = mkOption {
        type = types.nullOr (types.ints.between 1 100);
        default = null;
        example = 50;
        description = "Shut down at this battery charge (%), instead of when the UPS says the battery is low (often only a minute or two before it's empty).";
      };
    };
    tailscale = section "Remote access through Tailscale (docs: Remote Access)." {
      enable = enable "Join the tailnet." false;
      routers = mkOption {
        type = types.listOf types.str;
        default = nodesLib.masterKeys config;
        defaultText = literalExpression "lib.attrNames (lib.filterAttrs (_: n: n.master) nodes)";
        description = "The nodes that join it and route to your LAN: their keys in nodes, or hostnames.";
      };
      advertiseRoutes = mkOption {
        type = types.listOf types.str;
        default = [ config.lan.subnet ];
        defaultText = literalExpression "[ lan.subnet ]";
        description = "The networks the routers advertise to the tailnet.";
      };
      loginServer = mkOption {
        type = types.nullOr types.str;
        default = null;
        example = "https://headscale.example.org";
        description = "Your own Headscale's URL, instead of Tailscale's service.";
      };
    };
    tunnel =
      section
        "A tunnel to a VPS you rent, for a lab behind CGNAT: the VPS's ports 443 and 80 reach your gateway (docs: Remote Access)."
        {
          enable = enable "Run the tunnel's client on the master (without Kubernetes: on the gateway's node, gateway.node)." false;
          server = mkOption {
            type = types.str;
            default = "";
            example = "vps.example.com:2333";
            description = "The VPS's address and the tunnel's control port (its NixOS config: nixlab.nixosModules.tunnel-server).";
          };
        };
    diskEncryption =
      section "How encrypted disks (nodes.<name>.encrypt) are unlocked (docs: Encryption at Rest)."
        {
          tpm = enable "The TPM unlocks the disk at boot (when the machine boots as it did at install). false: always unlock by hand." true;
          remoteUnlock = enable "SSH on port 2222 in the boot stage, to unlock by hand (nixlab unlock). false: at the console only." true;
        };
    k3s = section "k3s tuning (docs: Configuration, k3s)." {
      stableNodePasswords = enable "Reinstalled workers rejoin with the same node password (new clusters only)." false;
      leaderElection = mkOption {
        type = types.nullOr (
          types.submodule {
            options = {
              leaseDuration = mkOption {
                type = types.str;
                default = "60s";
                description = "With k3s.leaderElection set (longer leader election for masters on slow disks; `{ }` takes these defaults): how long a leader's lease lasts (Kubernetes' default: 15s).";
              };
              renewDeadline = mkOption {
                type = types.str;
                default = "40s";
                description = "How long the leader keeps trying to renew it before it steps down (Kubernetes' default: 10s); shorter than leaseDuration.";
              };
            };
          }
        );
        default = null;
        example = { };
        description = "Longer control-plane leader election, for masters on slow disks: { } for the longer defaults.";
      };
      deadNodeTolerationSeconds = mkOption {
        # ("300" too: a number in quotes, as it used to be taken.)
        type = types.coercedTo (types.strMatching "0|[1-9][0-9]*") lib.toInt types.ints.unsigned // {
          description = "unsigned integer (like 300)";
        };
        default = 60;
        description = "How long pods stay on a node that stopped answering before they're started elsewhere (Kubernetes' default: 300).";
      };
    };
  };
}
