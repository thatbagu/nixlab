# docs/options/: the settings reference, generated from the typed settings
# (options.nix). One short page per topic, each option compact (name,
# description, type and default on one line), rather than one long page.
{
  pkgs,
  # The shared library (lib/).
  nixlab,
}:

let
  inherit (pkgs) lib;
  options =
    removeAttrs
      (lib.evalModules {
        specialArgs = {
          inherit nixlab;
          nixlabCatalog = nixlab.catalog.entries;
        };
        modules = [ ./options.nix ];
      }).options
      [ "_module" ];

  # The pages, in navigation order: each lists top-level settings, and every
  # setting belongs to exactly one page (checked below).
  pages = [
    {
      file = "machines";
      title = "Machines and access";
      intro = "Who you are on the nodes, which machines make up the lab, and how they're kept up to date.";
      settings = [
        "username"
        "timezone"
        "clusterSshKey"
        "profile"
        "nodes"
        "diskEncryption"
        "k3s"
        "autoUpgrade"
        "binaryCache"
      ];
    }
    {
      file = "network";
      title = "Network and DNS";
      intro = "Your domain and LAN, the services' addresses, the VPN and the edge proxy.";
      settings = [
        "domain"
        "cloudflare"
        "acmeEmail"
        "network"
        "networkPolicies"
        "lan"
        "dns"
        "upstreamDns"
        "metallbPool"
        "piholeIp"
        "wireguardIp"
        "nginxIp"
        "lanGatewayIp"
        "vpn"
        "wireguardUsers"
        "edge"
      ];
    }
    {
      file = "platform";
      title = "Platform layers and GitOps";
      intro = "The optional layers of the platform (all on by default) and how manifests reach the cluster.";
      settings = [
        "kubernetes"
        "gateway"
        "gitops"
        "gitRepository"
        "renderedBranch"
        "metallb"
        "longhorn"
        "ingress"
        "certManager"
        "pihole"
        "overrides"
      ];
    }
    {
      file = "apps";
      title = "Built-in apps";
      intro = "The apps nixlab ships, and the App Catalog's (apps.<name>.enable). Your own go in apps/ (see Adding Apps).";
      settings = [
        "apps"
        "sso"
        "statusPage"
        "auth"
      ];
    }
    {
      file = "operations";
      title = "Backups and monitoring";
      intro = "Backups of your volumes, alerts when something goes wrong, and what a removed app leaves behind.";
      settings = [
        "backups"
        "monitoring"
        "cleanup"
      ];
    }
    {
      file = "hardware";
      title = "Power, NAS and remote access";
      intro = "A UPS, file shares on a node's disks, and reaching the lab from outside.";
      settings = [
        "ups"
        "nas"
        "tailscale"
        "tunnel"
      ];
    }
  ];

  # Where each section's full explanation is.
  guides = {
    nodes = "../adding-nodes.md";
    diskEncryption = "../encryption.md";
    k3s = "../configuration.md#k3s";
    autoUpgrade = "../updates.md";
    vpn = "../wireguard.md";
    wireguardUsers = "../wireguard.md";
    edge = "../services.md";
    gitops = "../architecture.md#kubernetes-deployment-gitops";
    sso = "../sso.md";
    backups = "../backups.md";
    monitoring = "../monitoring.md";
    cleanup = "../troubleshooting.md#after-removing-an-app";
    ups = "../power.md";
    nas = "../nas.md";
    tailscale = "../remote-access.md";
    gateway = "../without-kubernetes.md#placing-the-core-services";
    dns = "../choices.md#dns-provider-pi-hole-blocky-adguard-home-or-technitium-dns-server";
  };

  listed = lib.concatMap (p: p.settings) pages;
  unlisted = lib.subtractLists listed (lib.attrNames options);
  doubled = lib.filter (s: lib.count (x: x == s) listed > 1) (lib.unique listed);

  docs = lib.filter (o: o.visible && !o.internal) (lib.optionAttrSetToDocList options);
  under = top: lib.filter (o: o.name == top || lib.hasPrefix "${top}." o.name) docs;

  value =
    v:
    if v == null then
      null
    else if v ? _type && v._type == "literalExpression" then
      v.text
    else if v ? _type && v._type == "literalMD" then
      v.text
    else
      builtins.toJSON v;
  # Text on one line, its <placeholders> escaped (mdBook reads them as HTML
  # tags) and its `|` escaped too (lib/helpers/strings.nix's mdCell, shared
  # with the other docs generators); in `code`, only joined (nothing is
  # HTML there).
  oneLine = nixlab.strings.mdCell;
  oneLineCode = s: lib.replaceStrings [ "\n" ] [ " " ] s;
  # A group of settings (a submodule itself, or a catalog app's, null until
  # set: its settings are listed, not it), and a setting with settings of
  # its own (a group, or a list or attribute set of them: a heading at the
  # top of a page).
  isSection = o: builtins.match "(open )?submodule.*|null or \\(submodule\\)" o.type != null;
  hasSettings = o: lib.hasInfix "submodule" o.type;
  # One that takes only its own settings (no freeformType), inside a
  # section (a top-level one is the section's heading).
  isGroup =
    o: lib.hasInfix "." o.name && builtins.match "submodule.*|null or \\(submodule\\)" o.type != null;

  # An anchor right before an option's bullet or heading, named after its
  # full path (e.g. `apps.nextcloud.dataSize`): mdBook-safe, and what every
  # other generated page's links to the Settings Reference target.
  anchor = o: ''<a id="${o.name}"></a>'';

  entry =
    o:
    let
      default = value (o.default or null);
    in
    # A group inside a section: what it is, its settings follow.
    if isGroup o then
      ''
        ${anchor o}
        - **`${o.name}`**: ${oneLine o.description}
      ''
    else if isSection o then
      ""
    else
      ''
        ${anchor o}
        - **`${o.name}`**: ${oneLine o.description}
          <br>*${oneLine o.type}*${
            lib.optionalString (default != null) ", default `${oneLineCode default}`"
          }
      '';

  # A group of settings (a submodule): its own heading.
  section =
    top:
    let
      os = under top;
      guide = guides.${top} or null;
    in
    ''
      ${anchor (lib.head os)}
      ## `${top}`

      ${oneLine (lib.head os).description}${
        lib.optionalString (guide != null)
          " More in the [guide](${guide})${
             # Open to settings no option declares (freeformType).
             lib.optionalString (lib.hasInfix "open submodule" (lib.head os)
             .type) ", including settings not listed here"
           }."
      }

      ${lib.concatMapStrings entry (lib.tail os)}
    '';

  page =
    p:
    let
      sections = lib.filter (t: hasSettings (lib.head (under t))) p.settings;
      single = lib.subtractLists sections p.settings;
    in
    pkgs.writeText "${p.file}.md" ''
      # ${p.title}

      ${oneLine p.intro} All of these go in `vars.nix`.

      <!-- Generated from modules/vars/options.nix (nix build .#options-doc): don't edit by hand. -->

      ${lib.concatMapStrings (t: lib.concatMapStrings entry (under t)) single}
      ${lib.concatMapStringsSep "\n" section sections}
    '';

  index = pkgs.writeText "README.md" ''
    # Settings Reference

    Every setting of `vars.nix`, by topic, with its type and default. Most labs
    only change a few of them; [Configuration](../configuration.md) explains
    how they fit together.

    ${lib.concatMapStrings (p: "- [${p.title}](./${p.file}.md): ${oneLine p.intro}\n") pages}
  '';
in
assert lib.assertMsg (unlisted == [ ])
  "modules/vars/doc.nix: put these settings on a page (pages, above): ${toString unlisted}; then run `nix run .#fix`";
assert lib.assertMsg (doubled == [ ])
  "modules/vars/doc.nix: these settings are on more than one page (pages, above): ${toString doubled}; keep each on one, then run `nix run .#fix`";
pkgs.runCommand "options" { } ''
  mkdir $out
  cp ${index} $out/README.md
  ${lib.concatMapStrings (p: "cp ${page p} $out/${p.file}.md\n") pages}
''
