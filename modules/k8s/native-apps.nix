# Native apps (nixlab.app with runtime = "native"): they run on a node, as
# a NixOS service or a Podman container (modules/nixos/native/apps), and get the
# platform from here: a Service with no pods whose endpoint is the node's
# address and the app's port, so the gateway routes https://<host> to it with
# a certificate, and the route's name reaches Pi-hole/ExternalDNS like any
# app's. (Traffic comes from the gateway's pods: over the pod network the
# nodes trust, or from another node's address. The port is opened to the
# nodes only, not your LAN: modules/nixos/native/apps.)
{
  lib,
  nixlab,
  config,
  vars,
  userVars,
  ...
}:

let
  apps = config.nixlab.nativeApps;
  nodeOf = nixlab.nodes.byHostname userVars;
  kube = userVars.kubernetes.enable;
  # Without Kubernetes, the gateway (Caddy) on its node: gateway.node, else
  # the first master. (Set, its address is vars/derived.nix's check.)
  gateway = nodeOf vars.core.gateway.node;

  # The node's address (the endpoint needs it before the assertions below
  # are checked: without one, the same message).
  addressOf = a: (nodeOf a.node).address or (throw message);
  message = "nixlab: please fix your native apps:\n${lib.concatMapStrings (e: "  - ${e}\n") errors}";

  errors =
    lib.concatLists (
      lib.mapAttrsToList (
        name: a:
        let
          n = nodeOf a.node;
        in
        if n == null then
          [
            "nixlab.app ${name}: node \"${a.node}\" isn't one of your nodes: use one of ${
              lib.concatMapStringsSep ", " (n: n.hostname) (lib.attrValues userVars.nodes)
            }"
          ]
        else
          lib.optional (!(n ? address))
            "nixlab.app ${name}: runs natively on ${a.node}, which needs a fixed address (nodes.<name>.address): the gateway reaches it there"
      ) apps
    )
    ++ lib.concatLists (
      lib.mapAttrsToList (
        name: a:
        lib.optionals (a.stateOn == "nas") (
          if !userVars.nas.enable then
            [
              "nixlab.app ${name}: stateOn = \"nas\" needs the NAS: turn it on (nas.enable = true), or keep the data on the app's node (stateOn = \"node\")"
            ]
          else
            lib.optional (!(nixlab.nodes.byRef userVars userVars.nas.node ? address))
              "nixlab.app ${name}: stateOn = \"nas\": the NAS node (nas.node) needs a fixed address (nodes.<name>.address)"
        )
      ) apps
    )
    # Without Kubernetes, an app on another node takes its port from the
    # gateway's address only (modules/nixos/native/apps).
    ++ lib.optionals (!kube && gateway != null && (gateway.address or null) == null) (
      lib.mapAttrsToList (
        name: a:
        "nixlab.app ${name}: runs on ${a.node}, behind the gateway on the first master, which needs a fixed address (nodes.${gateway.hostname}.address): ${a.node} lets the app's port in from there only"
      ) (lib.filterAttrs (_: a: a.host != null && a.node != gateway.hostname) apps)
    )
    ++ lib.concatLists (
      lib.mapAttrsToList (
        name: a:
        vars.exposure.errors name a.exposure ++ vars.exposure.vpnGroupErrors name a.exposure a.vpnGroups
      ) apps
    )
    ++ (
      let
        byNodePort = builtins.groupBy (a: "${a.node}:${toString a.port}") (lib.attrValues apps);
      in
      lib.concatLists (
        lib.mapAttrsToList (
          k: as:
          lib.optional (lib.length as > 1)
            "native apps ${
              lib.concatMapStringsSep ", " (a: a.name) as
            } all use port ${k}: give each its own port, or put them on different nodes"
        ) byNodePort
      )
    )
    # Route rules without Kubernetes: Caddy serves what it can serve exactly
    # (core/gateway/rules.nix), the rest is refused.
    ++ lib.optionals (!kube) (
      lib.concatLists (
        lib.mapAttrsToList (
          name: a:
          gatewayRules.nativeErrors {
            inherit name;
            inherit (a) namespace routeRules;
            inherit apps;
          }
        ) (lib.filterAttrs (_: a: a.routeRules != null && a.host != null && a.exposure != "none") apps)
      )
    )
    # (Behind the login, the rules would have to go through it too: not
    # yet.)
    ++ lib.concatLists (
      lib.mapAttrsToList (
        name: a:
        lib.optional (a.routeRules != null && (a.auth or false))
          "nixlab.app ${name}: routeRules and auth = true together aren't available for native apps yet (the rules would skip the login): drop one, or run the app on Kubernetes"
      ) apps
    );

  objects =
    a:
    let
      labels = {
        "app.kubernetes.io/name" = a.name;
      };
    in
    [
      {
        apiVersion = "v1";
        kind = "Service";
        metadata = {
          inherit (a) name namespace;
          inherit labels;
        };
        # No selector: its endpoint is the node (the EndpointSlice below).
        spec.ports = [
          {
            name = "http";
            port = 80;
            targetPort = a.port;
            protocol = "TCP";
          }
        ];
      }
      {
        apiVersion = "discovery.k8s.io/v1";
        kind = "EndpointSlice";
        metadata = {
          name = "${a.name}-native";
          inherit (a) namespace;
          labels = labels // {
            "kubernetes.io/service-name" = a.name;
            "endpointslice.kubernetes.io/managed-by" = "nixlab";
          };
        };
        addressType = "IPv4";
        ports = [
          {
            name = "http";
            inherit (a) port;
            protocol = "TCP";
          }
        ];
        endpoints = [
          {
            addresses = [ (addressOf a) ];
            conditions.ready = true;
          }
        ];
      }
    ]
    ++ (routing a).objects;

  # Its route, as its exposure says (lib/apps/common.nix routeFor), to its
  # Service.
  routing =
    a:
    let
      backend = {
        inherit (a) name;
        port = 80;
      };
    in
    nixlab.routeFor {
      inherit (a)
        name
        namespace
        host
        exposure
        vpnGroups
        ;
      inherit backend;
      labels."app.kubernetes.io/name" = a.name;
      rules = rulesOf a backend [
        (
          {
            backendRefs = [ backend ];
          }
          # responseHeaders, as nixlab.webApp sets them; auth = true: through
          # the login (apps/auth.nix), as nixlab.webApp's.
          // lib.optionalAttrs (a.responseHeaders != { } || a.auth) {
            filters =
              lib.optional (a.responseHeaders != { }) {
                type = "ResponseHeaderModifier";
                responseHeaderModifier.set = lib.mapAttrsToList (n: v: {
                  name = n;
                  value = v;
                }) a.responseHeaders;
              }
              ++ lib.optional a.auth {
                type = "ExtensionRef";
                extensionRef = {
                  group = "traefik.io";
                  kind = "Middleware";
                  name = "nixlab-auth";
                };
              };
          }
        )
      ];
    };
  gatewayRules = nixlab.core.gateway.rules;
  # Its routeRules, as nixlab.webApp's (each to the app unless it names a
  # backend; responseHeaders don't apply then), else `plain`.
  rulesOf =
    a: backend: plain:
    if a.routeRules != null then gatewayRules.withBackend backend a.routeRules else plain;
in
{
  options.nixlab.composeApps = lib.mkOption {
    type = lib.types.listOf lib.types.str;
    default = [ ];
    internal = true;
    description = "The apps made by nixlab.composeApp.";
  };

  options.nixlab.nativeAppErrors = lib.mkOption {
    type = lib.types.listOf lib.types.str;
    internal = true;
    readOnly = true;
    description = "What's wrong with the native apps: the render and every node refuse to build while there's one (modules/nixos/native/apps).";
  };

  options.nixlab.nativeBackups = lib.mkOption {
    type = lib.types.bool;
    internal = true;
    readOnly = true;
    description = "Whether native apps' data on their node is backed up (per-app backups with an S3 target: modules/nixos/native/apps), for nix run .#routes.";
  };

  options.nixlab.nativeApps = lib.mkOption {
    type = lib.types.attrsOf (
      lib.types.submodule (
        { name, ... }:
        {
          options = {
            name = lib.mkOption {
              type = lib.types.str;
              default = name;
            };
            namespace = lib.mkOption {
              type = lib.types.str;
              default = name;
            };
            node = lib.mkOption {
              type = lib.types.str;
              description = "The node (hostname) it runs on.";
            };
            port = lib.mkOption {
              type = lib.types.port;
              description = "The port it listens on, on the node.";
            };
            host = lib.mkOption {
              type = lib.types.nullOr lib.types.str;
              default = null;
            };
            exposure = lib.mkOption {
              type = lib.types.str;
              default = "lan";
              description = "Who can reach it: \"public\", \"lan\" (the LAN and the VPN), \"vpn\" (only VPN users) or \"none\" (no route).";
            };
            vpnGroups = lib.mkOption {
              type = lib.types.nullOr (lib.types.listOf lib.types.str);
              default = null;
              description = "exposure = \"vpn\": only these VPN groups' users (null: every VPN user).";
            };
            state = lib.mkOption {
              type = lib.types.listOf lib.types.str;
              default = [ ];
              description = "Its data: paths kept across reboots and backed up.";
            };
            devices = lib.mkOption {
              type = lib.types.listOf lib.types.str;
              default = [ ];
              description = "Host devices for its container (Podman apps; a NixOS-module app's own settings handle its devices).";
            };
            stateOn = lib.mkOption {
              type = lib.types.enum [
                "node"
                "nas"
              ];
              default = "node";
              description = "Where its data lives: on its node (kept across reboots, backed up), or on the NAS (NFS; the app can move to another node with its data).";
            };
            noBackup = lib.mkOption {
              type = lib.types.listOf lib.types.str;
              default = [ ];
              description = "State paths kept but not backed up (e.g. a database's live files, backed up as its dumps).";
            };
            repos = lib.mkOption {
              type = lib.types.attrsOf lib.types.str;
              default = { };
              description = "Each state path's backup repository (its volume's, <namespace>-<app>-<volume>: both runtimes share it); else named after the path.";
            };
            command = lib.mkOption {
              type = lib.types.nullOr (lib.types.listOf lib.types.str);
              default = null;
              description = "The container's command (entrypoint and arguments).";
            };
            image = lib.mkOption {
              type = lib.types.nullOr lib.types.str;
              default = null;
              description = "Run this container image under Podman (when there's no nixos module).";
            };
            # From a Compose file (composeApp runtime = "native"):
            containerPort = lib.mkOption {
              type = lib.types.nullOr lib.types.port;
              default = null;
              description = "The port inside the container, when it isn't `port` (published on the node as `port`).";
            };
            args = lib.mkOption {
              type = lib.types.nullOr (lib.types.listOf lib.types.str);
              default = null;
              description = "The container's arguments, keeping the image's entrypoint (when command isn't set).";
            };
            volumes = lib.mkOption {
              type = lib.types.listOf (lib.types.attrsOf lib.types.str);
              default = [ ];
              description = "Named volumes ({ source; target; mode = \"ro\" when read-only; }): /var/lib/nixlab/<app>/<source>, kept and backed up.";
            };
            sidecars = lib.mkOption {
              type = lib.types.attrsOf (
                lib.types.submodule {
                  options = {
                    image = lib.mkOption { type = lib.types.str; };
                    env = lib.mkOption {
                      type = lib.types.attrsOf lib.types.str;
                      default = { };
                    };
                    command = lib.mkOption {
                      type = lib.types.nullOr (lib.types.listOf lib.types.str);
                      default = null;
                    };
                    args = lib.mkOption {
                      type = lib.types.nullOr (lib.types.listOf lib.types.str);
                      default = null;
                    };
                    volumes = lib.mkOption {
                      type = lib.types.listOf (lib.types.attrsOf lib.types.str);
                      default = [ ];
                    };
                    podmanOptions = lib.mkOption {
                      type = lib.types.listOf lib.types.str;
                      default = [ ];
                    };
                  };
                }
              );
              default = { };
              description = "More containers next to the app, in its network (they reach each other on localhost).";
            };
            hostAliases = lib.mkOption {
              type = lib.types.listOf lib.types.str;
              default = [ ];
              description = "Names that point at 127.0.0.1 in the app's network (the Compose services' names).";
            };
            podmanOptions = lib.mkOption {
              type = lib.types.listOf lib.types.str;
              default = [ ];
              description = "More podman run options for its container (from resources, runAsUser, hostAliases, a Compose service's user, cap_add, ...).";
            };
            owner = lib.mkOption {
              type = lib.types.nullOr lib.types.int;
              default = null;
              description = "The uid its container runs as (runAsUser): its data directories are its.";
            };
            routeRules = lib.mkOption {
              type = lib.types.nullOr (lib.types.listOf lib.types.raw);
              default = null;
              description = "Its route's rules in full (Gateway API HTTPRoute rules, as nixlab.webApp's): on Kubernetes' gateway as they are, natively served by Caddy (core/gateway/rules.nix: what it can't serve exactly is refused).";
            };
            responseHeaders = lib.mkOption {
              type = lib.types.attrsOf lib.types.str;
              default = { };
              description = "Headers the gateway sets on every response (as nixlab.webApp's).";
            };
            auth = lib.mkOption {
              type = lib.types.bool;
              default = false;
              description = "Behind the login (vars.nix auth: only auth.allowedEmails get in): Traefik's forward-auth middleware on Kubernetes, Caddy's forward_auth natively (modules/nixos/native/gateway).";
            };
            nixos = lib.mkOption {
              type = lib.types.nullOr lib.types.deferredModule;
              default = null;
              description = "A NixOS module that runs it (services.<name>, ...).";
            };
            unit = lib.mkOption {
              type = lib.types.nullOr lib.types.str;
              default = null;
              description = "With `nixos`: its main systemd service (without .service), when it isn't the one named like the app or the one with its state (lib/native-state.nix unitOf): what its backup stops, its env goes to and nixlab logs shows.";
            };
            handoverUnits = lib.mkOption {
              type = lib.types.listOf lib.types.str;
              default = [ ];
              description = "With `nixos`: more systemd services (without .service) to gate behind its takeover (lib/native-state.nix handoverUnitsOf), besides `unit` and any whose StateDirectory=, ReadWritePaths= or WorkingDirectory= is already one of its state paths: for a unit the derivation can't find that way (e.g. a database with no declarative confinement of its own), so it can't initialise a volume before the takeover's restored it.";
            };
            env = lib.mkOption {
              type = lib.types.attrsOf lib.types.str;
              default = { };
            };
            secretEnv = lib.mkOption {
              type = lib.types.attrsOf (lib.types.attrsOf lib.types.str);
              default = { };
              description = "{ VAR = { secret; key; }; }, from secrets/k8s/<namespace>/<secret>.yaml.";
            };
            secretFiles = lib.mkOption {
              type = lib.types.attrsOf (lib.types.attrsOf lib.types.str);
              default = { };
              description = "{ <sops-nix name> = { secret; key; }; }: a key of secrets/k8s/<namespace>/<secret>.yaml as a file on its node, /run/secrets/<name>, root's (a catalog entry's secrets: app.secretFiles).";
            };
            syncWave = lib.mkOption {
              type = lib.types.int;
              default = 4;
            };
          };
        }
      )
    );
    default = { };
    internal = true;
    description = "Apps that run natively on a node (nixlab.app runtime = \"native\").";
  };

  config = {
    nixlab.nativeAppErrors = errors;
    nixlab.nativeBackups = vars.backups.apps.enable && vars.backups.appsRepository != null;
    applications = lib.mapAttrs (_: a: {
      inherit (a) namespace syncWave;
      assertions = [
        {
          assertion = errors == [ ];
          inherit message;
        }
      ];
      yamls = map builtins.toJSON (objects a);
    }) apps;
    nixlab.gateway.exposures = lib.concatMapAttrs (_: a: (routing a).gateway.exposures) apps;
    # Behind the login (apps/auth.nix): on Kubernetes the oauth2-proxy and
    # this app's middleware, natively the login's Secret (Caddy and
    # oauth2-proxy are the gateway node's).
    nixlab.auth.apps = lib.mapAttrs (_: a: { inherit (a) namespace exposure; }) (
      lib.filterAttrs (_: a: a.auth && a.host != null && a.exposure != "none") apps
    );
  };
}
