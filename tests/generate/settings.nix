# vars.nix's settings' cheap checks, derived from the typed options
# (modules/vars/options.nix) and the checks across settings
# (modules/vars/derived.nix): for every enum and boolean setting, that a
# base lab with it set to another value still renders (no VM, no toplevel
# build: the same cheap render tests/generate/catalog.nix and platform.nix
# use), plus pairwise combinations of the three main axes (how apps run,
# storage, the pod network); and for every assertion in derived.nix, a
# minimal settings combination that triggers it, with its message
# (modules/vars/default.nix's typedVars/derivedOf: the same cheap, lab-free
# path tests/unit/validation.nix's refusal checks use).
#
# Free-form settings (strings, numbers, attribute sets: nodes,
# wireguardUsers, apps' own, overrides, ...) have no enumerable values, so
# they're left out; apps.<name>'s own settings are the catalog's tests
# (tests/generate/catalog.nix). A setting already one of tests/labs.nix's
# variants (profile = "single", kubernetes.enable = false, ...) reuses it
# instead of a lab of its own. A value that's refused on its own (it needs
# another setting too) is left to the assertion that covers it
# (tests.skip says which).
{
  lib,
  pkgs,
}:

{
  baseVars,
  derivedOf,
}:

{ lab }:

let
  nixlabDeps = import ../nixlab-deps.nix { inherit lib; };
  # options.nix's aspect enums read nixlab.core: nixlabDeps' own nixlab
  # already has it (tests/nixlab-deps.nix).
  inherit (nixlabDeps) nixlab;

  # The typed options (modules/vars/options.nix), read with no lab (no
  # mkNixlab, no catalog beyond nixlab's own): just their declarations.
  options =
    removeAttrs
      (lib.evalModules {
        specialArgs = {
          inherit nixlab;
          nixlabCatalog = nixlab.catalog.entries;
        };
        modules = [ ../../modules/vars/options.nix ];
      }).options
      [
        "_module"
        # Apps' own settings (enable, exposure, ...): the catalog's tests
        # (tests/generate/catalog.nix), not duplicated per app here.
        "apps"
      ];

  # Every option declared directly inside a submodule (a section, or one
  # inside it): its sub-options, by name (modules/vars/options.nix's
  # `section`, or a plain attrset of them, e.g. monitoring.prometheus.ui).
  subOptionsOf =
    submoduleType:
    removeAttrs (submoduleType.getSubOptions [ ]) [
      "_module"
      "_freeformOptions"
    ];

  # Every bool or enum leaf reachable from `node` (an option, or a plain
  # group of them), at `path`: { path; values; default; }. A submodule
  # (direct, or through nullOr) is walked the same way, into its own
  # sub-options (subOptionsOf): its leaves' own defaults, not the
  # submodule option's.
  walk =
    path: node:
    if lib.isOption node then
      let
        t = if node.type.name == "nullOr" then node.type.nestedTypes.elemType else node.type;
        default = node.default or null;
      in
      if t.name == "bool" then
        [
          {
            inherit path default;
            values = [
              true
              false
            ];
          }
        ]
      else if t.name == "enum" then
        [
          {
            inherit path default;
            inherit (t.functor.payload) values;
          }
        ]
      else if t.name == "submodule" then
        walk path (subOptionsOf t)
      else
        [ ]
    else
      lib.concatLists (
        lib.mapAttrsToList (k: v: walk (path ++ [ k ]) v) (
          removeAttrs node [
            "_module"
            "_freeformOptions"
          ]
        )
      );

  leaves = walk [ ] options;
  # A leaf's path as a check name can take it: no dots (the build script
  # addresses each check as .#checks.<system>.<name>, a flake attrpath,
  # where a dot would split it in two).
  dashed = path: lib.concatStringsSep "-" path;

  # One alternate value per leaf (keeps the count sane: a multi-valued
  # enum would otherwise multiply it). Bools: the other value. Enums: the
  # first one that isn't the leaf's own default (null, with nullOr: every
  # value counts as non-default, so the first one is used).
  valueOf =
    l:
    if
      l.values == [
        true
        false
      ]
    then
      !(if l.default == null then false else l.default)
    else
      lib.head (lib.filter (v: v != l.default) l.values ++ [ (lib.head l.values) ]);

  # Settings already covered by one of tests/labs.nix's variants: reuse it
  # (no lab of our own), by the leaf's dashed path.
  reused = {
    "profile" = "single";
    "network-stack" = "cilium";
    "kubernetes-enable" = "no-kubernetes-multi";
    "gitops-engine" = "flux";
    "storage-enable" = "local-storage";
    "gitops-enable" = "no-gitops";
    "cloudflare-enable" = "no-cloudflare";
    "nas-enable" = "nas";
  };
  reusedValue = {
    "profile" = "single";
    "network-stack" = "cilium";
    "kubernetes-enable" = false;
    "gitops-engine" = "flux";
    "storage-enable" = false;
    "gitops-enable" = false;
    "cloudflare-enable" = false;
    "nas-enable" = true;
  };

  # A value that's refused on its own: it needs another setting too
  # (an assertion in modules/vars/derived.nix covers it: see its `skip`).
  skipped = {
    "backups-appendOnly" =
      "needs backups.apps.enable or backups.enable with backups.offsite.enable (assertion/backups-appendonly-protect)";
    "gateway-implementation" =
      "\"cilium\" alone is refused: it needs network.stack = \"cilium\" too (assertion/ingress-cilium-needs-network)";
    "storage-longhorn-ui-login" = "needs sso.enable (assertion/storage-longhorn-ui-login-needs-sso)";
    "tunnel-enable" = "needs tunnel.server (assertion/tunnel-needs-server)";
  };

  # A value chosen by hand, with its override, over a leaf's own generic
  # pick (valueOf): either because every value needs a companion setting
  # to render (ups.node), or because the generic pick (the first
  # non-default) would itself need one (an exposure that would be public
  # without a login of its own: "lan" instead, which every exposure
  # setting takes; metallb.enable = false on several nodes with flannel
  # can't serve "lan" at all, a module-level assertion of the gateway's
  # own, modules/k8s/platform/core/gateway.nix: Cilium instead, which
  # gives services their addresses itself).
  chosen = {
    "ups-enable" = {
      value = true;
      override = {
        ups = {
          enable = true;
          node = "tmaster";
        };
      };
    };
    "storage-longhorn-ui-exposure".value = "lan";
    "monitoring-prometheus-ui-exposure".value = "lan";
    "monitoring-alertmanager-ui-exposure".value = "lan";
    "metallb-enable" = {
      value = false;
      override = {
        metallb.enable = false;
        network.stack = "cilium";
        nodes.tmaster.address = "192.168.1.10";
      };
    };
  };

  showVal = v: if builtins.isBool v then (if v then "true" else "false") else toString v;

  checkName = def: aspect: "${lib.replaceStrings [ "/" ] [ "-" ] def}-${aspect}";

  # One setting's definition: reused (an existing lab, the value it's
  # already at), skipped (an assertion covers it), or its own lab (the
  # base lab with this one setting changed).
  settingOf =
    l:
    let
      name = dashed l.path;
      def = "setting/${name}";
      sources = [
        "modules/vars/options.nix"
        "tests/generate/settings.nix"
      ];
    in
    if reused ? ${name} then
      lib.nameValuePair def {
        inherit sources;
        aspects.${showVal reusedValue.${name}}.check =
          pkgs.runCommand (checkName def (showVal reusedValue.${name}))
            {
              r = (lab reused.${name}).nixidyEnv.environmentPackage;
            }
            "touch $out";
      }
    else if skipped ? ${name} then
      lib.nameValuePair def {
        inherit sources;
        skip = skipped.${name};
      }
    else
      let
        value = chosen.${name}.value or (valueOf l);
        aspect = showVal value;
        override = chosen.${name}.override or (lib.setAttrByPath l.path value);
        labName = "setting-${name}-${aspect}";
      in
      lib.nameValuePair def {
        inherit sources;
        labs.${labName}.overrides = override;
        aspects.${aspect}.check = pkgs.runCommand (checkName def aspect) {
          r = (lab labName).nixidyEnv.environmentPackage;
        } "touch $out";
      };

  # The three main axes (how apps run, storage, the pod network), each a
  # minimal valid override of its own (companions the lone setting needs:
  # a native lab's nodes need fixed addresses, Cilium needs the first
  # master's); pairwise, so every pair of axes is tried together once
  # (holding the third at its default), not the full cross product.
  # Native and Cilium don't pair (the pod network is a Kubernetes thing:
  # nothing runs on it without Kubernetes).
  axes = {
    native = {
      kubernetes.enable = false;
      nodes.tmaster.address = "192.168.1.1";
      nodes.tworker.address = "192.168.1.2";
    };
    localStorage.storage.enable = false;
    cilium = {
      network.stack = "cilium";
      nodes.tmaster.address = "192.168.1.10";
    };
  };
  pairwise = {
    "runtime-storage" = lib.recursiveUpdate axes.native axes.localStorage;
    "storage-network" = lib.recursiveUpdate axes.localStorage axes.cilium;
  };
  pairwiseDefs = lib.mapAttrs' (
    name: overrides:
    let
      def = "setting/pairwise-${name}";
      labName = "setting-pairwise-${name}";
    in
    lib.nameValuePair def {
      sources = [
        "modules/vars/options.nix"
        "tests/generate/settings.nix"
      ];
      labs.${labName}.overrides = overrides;
      aspects.render.check = pkgs.runCommand (checkName def "render") {
        r = (lab labName).nixidyEnv.environmentPackage;
      } "touch $out";
    }
  ) pairwise;

  # modules/vars/derived.nix's checks across settings: a minimal settings
  # combination that triggers each one, and its message (a substring: the
  # setting's name, not the whole sentence). Those over a dynamic list
  # (wireguardUsers, nodes, nas.shares, sso.clients, cloudflare.ddns.records)
  # aren't a single vars.nix combination: `skip` says so, and where they're
  # already checked by hand.
  varsWith =
    {
      overrides ? { },
      replace ? { },
    }:
    lib.recursiveUpdate baseVars overrides // replace;
  errorsOf = args: (derivedOf (varsWith args)).errors;

  assertions = {
    network-cilium-metallb = {
      args.overrides = {
        network.stack = "cilium";
        metallb.enable = true;
      };
      message = "leave metallb off (Cilium gives services their addresses)";
    };
    network-cilium-single = {
      args.overrides = {
        network.stack = "cilium";
        profile = "single";
      };
      message = "doesn't work with profile = \"single\"";
    };
    network-cilium-needs-pool = {
      args.overrides = {
        network.stack = "cilium";
        metallbPool = "";
      };
      message = "needs metallbPool";
    };
    network-cilium-needs-apiserver = {
      args.overrides.network.stack = "cilium";
      message = "needs the first master's fixed address";
    };
    ingress-cilium-needs-network = {
      args.overrides.gateway.implementation = "cilium";
      message = "needs network.stack = \"cilium\"";
    };
    edge-cilium-conflict = {
      args.overrides = {
        edge.enable = true;
        gateway.implementation = "cilium";
      };
      message = "doesn't work with gateway.implementation = \"cilium\"";
    };
    signal-proxy-needs-ingress = {
      args.overrides = {
        apps."signal-proxy".enable = true;
        ingress.enable = false;
      };
      message = "apps.signal-proxy needs ingress.enable = true";
    };
    signal-proxy-needs-certmanager = {
      args.overrides = {
        apps."signal-proxy".enable = true;
        certManager.enable = false;
      };
      message = "apps.signal-proxy needs certManager.enable = true";
    };
    signal-proxy-needs-cloudflare = {
      args.overrides = {
        apps."signal-proxy".enable = true;
        cloudflare.enable = false;
      };
      message = "apps.signal-proxy needs Cloudflare";
    };
    edge-needs-ingress = {
      args.overrides = {
        edge.enable = true;
        ingress.enable = false;
      };
      message = "edge.enable needs ingress.enable = true";
    };
    telegram-proxy-needs-ingress = {
      skip = "the same `need` helper as edge-needs-ingress and signal-proxy-needs-ingress, already exercised there";
    };
    statuspage-needs-ingress = {
      skip = "the same `need` helper as edge-needs-ingress and signal-proxy-needs-ingress, already exercised there";
    };
    backups-enable-needs-storage = {
      args.overrides = {
        backups.enable = true;
        storage.enable = false;
      };
      message = "backups.enable needs storage.enable = true";
    };
    backups-target-format = {
      args.overrides = {
        backups.enable = true;
        backups.target = "bogus";
      };
      message = "must look like s3://";
    };
    backups-offsite-needs-nfs = {
      args.overrides = {
        backups.enable = true;
        backups.offsite.enable = true;
      };
      message = "backups.offsite needs an nfs://";
    };
    backups-apps-needs-s3 = {
      args.overrides = {
        backups.apps.enable = true;
        backups.target = "";
      };
      message = "backups.apps needs an S3 target";
    };
    backups-appendonly-protect = {
      args.overrides.backups.appendOnly = true;
      message = "turn one of them on";
    };
    backups-appendonly-longhorn-delete = {
      args.overrides = {
        backups.enable = true;
        backups.appendOnly = true;
      };
      message = "Longhorn deletes its old backups itself";
    };
    sso-needs-vpn = {
      # Dex needs the VPN (its own requires); Authelia (sso.provider's
      # default) doesn't, so this is pinned to the provider this is
      # broken for.
      args.overrides = {
        sso = {
          enable = true;
          provider = "dex";
        };
        vpn.enable = false;
      };
      message = "sso.enable needs vpn.enable = true";
    };
    sso-needs-certmanager = {
      # Dex needs certManager too (its own requires); Authelia doesn't.
      args.overrides = {
        sso = {
          enable = true;
          provider = "dex";
        };
        certManager.enable = false;
      };
      message = "sso.enable needs certManager.enable = true";
    };
    storage-longhorn-ui-login-needs-sso = {
      args.overrides.storage.longhorn.ui.login = true;
      message = "needs single sign-on (sso.enable = true)";
    };
    single-one-node = {
      args.overrides.profile = "single";
      message = "is for one node";
    };
    single-needs-address = {
      args = {
        overrides.profile = "single";
        replace.nodes.tmaster = baseVars.nodes.tmaster;
      };
      message = "give the node its fixed address";
    };
    nginxip-needed = {
      args.overrides.gateway.address = null;
      message = "gateway.address: give the gateway its address";
    };
    dns-address-needed = {
      args.overrides.dns.address = null;
      message = "dns.address: give the DNS server its address";
    };
    wireguardip-needed = {
      args.overrides.vpn.address = null;
      message = "vpn.address: give the VPN its address";
    };
    rebootwindow-equal = {
      args.overrides.autoUpgrade.rebootWindow = {
        lower = "05:00";
        upper = "05:00";
      };
      message = "give the window a length";
    };
    telegram-chatid-needed = {
      args.overrides = {
        monitoring.enable = true;
        monitoring.alerts.telegram.enable = true;
      };
      message = "give it the chat's ID";
    };
    exposure-vpn-needs-vpn = {
      args.overrides = {
        statusPage.exposure = "vpn";
        vpn.enable = false;
      };
      message = "serves it only through the VPN, which is off";
    };
    lan-gateway-ip-collision = {
      args.overrides.lanGatewayIp = baseVars.gateway.address;
      message = "is also gateway.address";
    };
    ups-node-invalid = {
      args.overrides.ups = {
        enable = true;
        node = "doesnotexist";
      };
      message = "ups.node must be the node the UPS is plugged into";
    };
    tunnel-needs-server = {
      args.overrides.tunnel.enable = true;
      message = "tunnel.enable needs tunnel.server";
    };
    dns-pihole-overrides = {
      args.overrides = {
        dns.provider = "blocky";
        overrides.pihole.values.replicaCount = 2;
      };
      message = "overrides.pihole changes Pi-hole's Helm values, but dns.provider = \"blocky\" runs no Pi-hole";
    };
    tailscale-router-invalid = {
      args.overrides = {
        tailscale.enable = true;
        tailscale.routers = [ "doesnotexist" ];
      };
      message = "tailscale.routers: \"doesnotexist\" isn't one of your nodes";
    };
    vpn-user-checks = {
      skip = "wireguardUsers is a dynamic list (addresses, groups): checked per user by hand (tests/unit/validation.nix, core-vpn.nix), not a single vars.nix combination";
    };
    node-checks = {
      skip = "nodes is a dynamic list (masters, clusterInit): checked by hand (tests/unit/core-placement.nix), not a single vars.nix combination";
    };
    ddns-zone-checks = {
      skip = "cloudflare.ddns.records is a dynamic list: checked by hand, not a single vars.nix combination";
    };
    sso-client-checks = {
      skip = "sso.clients is a dynamic list (ids, duplicates): checked by hand (tests/unit/sso.nix), not a single vars.nix combination";
    };
    nas-share-checks = {
      skip = "nas.shares and nas.users are dynamic lists: checked by hand, not a single vars.nix combination";
    };
  };

  assertionDefs = lib.mapAttrs' (
    name: a:
    let
      def = "assertion/${name}";
      sources = [
        "modules/vars/derived/assertions.nix"
        "tests/generate/settings.nix"
      ];
    in
    lib.nameValuePair def (
      if a ? skip then
        {
          inherit sources;
          inherit (a) skip;
        }
      else
        let
          errs = errorsOf a.args;
          found = lib.any (lib.hasInfix a.message) errs;
        in
        {
          inherit sources;
          aspects.refused.check = pkgs.runCommand (checkName def "refused") { } (
            if found then
              "touch $out"
            else
              ''
                echo "assertion/${name}: expected an error containing:"
                echo ${lib.escapeShellArg a.message}
                echo "got:"
                ${lib.concatMapStrings (e: "echo ${lib.escapeShellArg e}\n") errs}
                exit 1
              ''
          );
        }
    )
  ) assertions;
in
lib.listToAttrs (map settingOf leaves) // pairwiseDefs // assertionDefs
