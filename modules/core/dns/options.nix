# The lab's DNS, as vars.nix sees it: a module of nixlab's top-level
# evaluation (modules/top-level.nix), contributing these settings to
# nixlab.modules.vars.dns, which modules/vars/options.nix imports with every
# other feature's (nixlab.core.top) - not by this file's name. So the whole
# aspect - NixOS (providers/<p>/native.nix), nixidy
# (providers/<p>/kubernetes.nix) and these settings - stays in one folder
# (docs/architecture-direction.md, "One folder per feature", step F). A
# section (like every other multi-setting option in options.nix): takes
# only the settings below, any other one is a mistake, not silently
# ignored. `nixlab` is still the vars evaluation's own argument (the shared
# library: its net helpers, nixlab.core's providers), until that evaluation
# moves into the top-level one too.
{
  nixlab.modules.vars.dns =
    {
      lib,
      config,
      nixlab,
      ...
    }:

    let
      inherit (lib) mkOption types literalExpression;
      inherit (nixlab) net;
      kube = config.kubernetes.enable;
      ipv4 = types.addCheck types.str net.isIPv4 // {
        description = "IPv4 address (like 192.168.1.10)";
      };
    in
    {
      options.dns = mkOption {
        type = types.submodule {
          options = {
            enable = mkOption {
              type = types.bool;
              default = kube;
              defaultText = literalExpression "kubernetes.enable";
              description = "Run the lab's DNS server (off: the VPN and your devices use upstreamDns).";
            };
            node = mkOption {
              type = types.nullOr types.str;
              default = null;
              defaultText = literalExpression "the first master (by hostname)";
              example = "worker1";
              description = "Without Kubernetes: the node that runs it, by its key in nodes or its hostname (default: the first master). Your devices and VPN clients use it as their DNS server: it needs its fixed address (nodes.<name>.address). Ignored with Kubernetes (k3s schedules it), with a warning.";
            };
            provider = mkOption {
              # core/dns/'s providers.
              type = types.enum (lib.attrNames nixlab.core.dns.providers);
              default = "pihole";
              description = "Which DNS server: Pi-hole or AdGuard Home (a web UI, query log, routed names from ExternalDNS on Kubernetes) or Blocky (lighter, stateless, no UI: every name from the render) or Technitium DNS Server (a web UI and query log too, configured entirely through its own HTTP API). All four serve your routes, block Steven Black's list and forward the rest to upstreamDns. Switching is config only: edits made in Pi-hole's, AdGuard's or Technitium's UI and their query log don't carry over (docs/choices.md, DNS provider). See modules/core/dns/.";
            };
            dnssec = mkOption {
              type = types.bool;
              default = true;
              description = "Validate DNSSEC on upstream (forwarded) lookups. One meaning for every provider (core/dns/'s own `dnssec` capability, docs/choices.md): Pi-hole, AdGuard Home and Technitium DNS Server each map it to their own validation setting (dns.dnssec in pihole.toml, dns.enable_dnssec, dnssecValidation); Blocky has no DNSSEC validation support at all, so the setting has no effect with it. On by default for the three that can: turn it off only if upstreamDns itself doesn't fully support DNSSEC (EDNS, DS/DNSKEY) - a forwarder that doesn't will make every forwarded lookup SERVFAIL, not just signed ones (DNSSEC validation support, TechnitiumSoftware/DnsServer's own wiki: it validates independently even behind a forwarder, never just trusting its AD bit).";
            };
            address = mkOption {
              type = types.nullOr ipv4;
              default = null;
              description = "The DNS server's address (from the MetalLB pool).";
            };
          };
        };
        default = { };
        description = "The lab's DNS server: which one runs (dns.enable turns it on, dns.node and dns.address place it, whichever it is).";
      };
    };
}
