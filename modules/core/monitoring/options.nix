# Monitoring, as vars.nix sees it: declared here, not in
# modules/vars/options.nix (which only imports this file through its own
# `imports`), so the whole aspect - NixOS (Prometheus and Alertmanager on
# monitoring.node, ./prometheus) and these settings - stays in one folder
# (docs/architecture-direction.md, "One folder per feature"). A section
# (like every other multi-setting option in options.nix): takes only the
# settings below, any other one is a mistake, not silently ignored.
{
  lib,
  ...
}:

let
  inherit (lib) mkOption types literalExpression;

  enable =
    description: default:
    mkOption {
      type = types.bool;
      inherit default description;
    };
  # A group that takes only the settings listed: any other one is a
  # mistake (with a "did you mean"), not silently ignored.
  section =
    description: options:
    mkOption {
      type = types.submodule { inherit options; };
      default = { };
      inherit description;
    };
  str =
    description: default:
    mkOption {
      type = types.str;
      inherit default description;
    };
  # Who can reach a web UI (docs: Adding Apps, "Who can reach an app"): the
  # same enum modules/vars/options.nix's own webUis use, redeclared here
  # (like core/dns/options.nix's own ipv4) so this file stays
  # self-contained.
  exposureType = types.enum [
    "public"
    "lan"
    "vpn"
    "none"
  ];
  # A web UI's settings (modules/vars/options.nix's own webUi, redeclared
  # here the same way): both of monitoring's are unauthenticated (Prometheus
  # and Alertmanager have no login of their own).
  webUi =
    { what, host }:
    section
      "${what} at https://${host}.<domain> (on Kubernetes; docs: Services, \"The platform's web UIs\")."
      {
        enable = enable "Route it." true;
        exposure = mkOption {
          type = types.nullOr exposureType;
          default = null;
          description = "Who can reach it: \"lan\" (your LAN and the VPN), \"vpn\" (only VPN users), \"public\" (anyone) or \"none\" (no route). Default: \"lan\" behind the login with single sign-on (sso.enable, with Traefik), otherwise \"vpn\" for the admin group (\"none\" without the VPN). Never \"public\" without the login: it has no login of its own.";
        };
        vpnGroups = mkOption {
          type = types.nullOr (types.listOf types.str);
          default = null;
          example = [ "admin" ];
          description = "With exposure = \"vpn\": only these VPN groups' users get in. Default: [ \"admin\" ].";
        };
        login = mkOption {
          type = types.nullOr types.bool;
          default = null;
          description = "Behind nixlab's login (with exposure \"lan\" or \"public\"): single sign-on through Dex, letting in the admin group's VPN users (they log in over the VPN once; the session then works on your LAN too). Needs sso.enable and Traefik. Default: on when those are.";
        };
      };
in
{
  options.monitoring = mkOption {
    type = types.submodule {
      options = {
        enable = enable "Run monitoring." false;
        node = mkOption {
          type = types.nullOr types.str;
          default = null;
          defaultText = literalExpression "the first master (by hostname)";
          example = "worker1";
          description = "Without Kubernetes: the node that runs Prometheus and Alertmanager, by its key in nodes or its hostname (default: the first master). It scrapes every node's exporters, which accept its address only. Ignored with Kubernetes (k3s schedules it), with a warning.";
        };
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
        };
        alertmanager.ui = webUi {
          what = "Alertmanager's web UI (alerts and silences: it can silence them)";
          host = "alertmanager";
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
    };
    default = { };
    description = "Prometheus, Alertmanager and (full flavor) Grafana (docs: Monitoring).";
  };
}
