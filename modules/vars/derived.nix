# What nixlab derives from your settings: read-only options under
# `_nixlab.derived` (nixlab's own namespace, so no setting of yours,
# extraVarsModules', can collide with it), computed from the evaluated
# settings (options.nix: typed, defaults filled in), never from vars.nix as
# written. The modules read them as `vars` (nixidy's, a special argument
# from mkNixlab), `derived` (the NixOS modules') or `_nixlab.derived` of the
# settings they're given (lib/apps, the catalog's wiring, the tools): vars.layers.metallb, vars.vpn.serverIp,
# vars.exposure.of.
#
# Also the checks across settings (`assertions`, which extraVarsModules add
# their own to, as in NixOS): every one that fails is a vars.nix mistake, and
# nothing renders or builds while there is one (lib/build/mk-nixlab.nix lists
# them all). What a single setting must look like is its type's job
# (options.nix), not a check's.
#
# The mechanics (addresses, names) are lib/'s helpers; what's here is
# nixlab's policy: which layers run, where services get their addresses, who
# can reach an app.
{
  lib,
  config,
  ...
}:

let
  inherit (lib) mkOption types;
  net = import ../../lib/net.nix { inherit lib; };
  names = import ../../lib/names.nix { inherit lib; };
  nodesLib = import ../../lib/nodes.nix { inherit lib; };
  inherit (import ../../lib/attrs.nix { inherit lib; }) withoutNulls;

  d = config._nixlab.derived;

  # A derived value: read-only, and not a setting (not in the Settings
  # Reference).
  value =
    type: description:
    mkOption {
      inherit type description;
      readOnly = true;
      internal = true;
    };
  # A function: what it returns is checked against `type` at each call.
  function = type: value (types.functionTo type);
  bool = value types.bool;
  str = value types.str;
  nullStr = value (types.nullOr types.str);
  strs = value (types.listOf types.str);
  raw = value types.raw;

  # A check: when `assertion` is false, `message` is reported.
  check = assertion: message: { inherit assertion message; };
  failed = checks: map (c: c.message) (lib.filter (c: !c.assertion) checks);
  # What needs these layers on.
  need =
    what: enabled: layers:
    map (l: check (!enabled || d.layers.${l}) "${what} needs ${l}.enable = true") layers;

  nodes = lib.attrValues config.nodes;
  # Your nodes' names, for a setting that names one.
  nodeNames =
    if config.nodes == { } then
      "(none yet: add one to nodes)"
    else
      lib.concatMapStringsSep ", " (n: "\"${n}\"") (lib.attrNames config.nodes);

  # Without Kubernetes, the core services and the node each runs on: its
  # setting (<service>.node, by key or hostname), else the first master.
  coreServices = [
    "gateway"
    "pihole"
    "vpn"
    "monitoring"
  ];
  coreOn = {
    gateway = true;
    pihole = config.pihole.enable;
    vpn = config.vpn.enable;
    monitoring = config.monitoring.enable;
  };
  coreNodeOf =
    service:
    let
      ref = config.${service}.node;
    in
    if ref == null then nodesLib.firstMaster config else nodesLib.byRef config ref;
  # (A catalog entry's apps.<name> is null until it's set.)
  appOn = name: (config.apps.${name} or null) != null && config.apps.${name}.enable;
  # The single node of profile = "single" (as set: its unset settings null).
  theSingleNode = if d.single && builtins.length nodes == 1 then builtins.head nodes else null;

  # nixlab's VPN groups, which vpn.groups changes and adds to. A peer outside
  # admin reaches only its group's allowedNetworks (plus Pi-hole and the VPN
  # proxy): family the LAN, friends and guests apps through the VPN proxy.
  # admin is never restricted (its allowedNetworks isn't used).
  defaultGroups = {
    admin.allowedNetworks = [ "0.0.0.0/0" ];
    family.allowedNetworks = [ config.lan.subnet ];
    friends.allowedNetworks = [ ];
    guests.allowedNetworks = [ ];
  };

  # A user's address: .2 to .254 of the subnet (.1 is the server, .0 and
  # .255 aren't hosts), and their own: the VPN's Caddy vouches for a user to
  # single sign-on by their address, so two users on one would sign in as
  # each other.
  vpnChecks =
    let
      hostPart = ip: net.ipv4ToInt ip - net.ipv4ToInt d.vpn.network;
      enabledByIp = builtins.groupBy (name: config.wireguardUsers.${name}.ip) (
        lib.attrNames (lib.filterAttrs (_: u: u.enabled) config.wireguardUsers)
      );
    in
    lib.mapAttrsToList (
      name: u:
      if !net.contains d.vpn.subnet u.ip then
        check false "wireguardUsers.${name}.ip (${u.ip}) isn't in vpn.subnet ${d.vpn.subnet}: use .2 to .254 of it (or leave ip out: nixlab add-wg-user picks a free one)"
      else
        check (hostPart u.ip >= 2 && hostPart u.ip <= 254)
          "wireguardUsers.${name}.ip (${u.ip}): use .2 to .254 of vpn.subnet ${d.vpn.subnet} (.1 is the VPN server)"
    ) config.wireguardUsers
    ++ lib.mapAttrsToList (
      ip: users:
      check (builtins.length users == 1)
        "wireguardUsers: ${builtins.concatStringsSep ", " users} have the same ip (${ip}): give each user an address of their own (single sign-on tells users apart by it)"
    ) enabledByIp
    # The same groups on Kubernetes and natively (vpn.groups): an unknown
    # one would mean no access natively, and fail on Kubernetes. A user who
    # connects needs one.
    ++ lib.mapAttrsToList (
      name: u:
      if u.group == null then
        check (!u.enabled)
          "wireguardUsers.${name}.group: give the user a VPN group to connect: ${builtins.concatStringsSep ", " d.vpn.groupNames} (vpn.groups adds more)"
      else
        check (builtins.elem u.group d.vpn.groupNames) "wireguardUsers.${name}.group = \"${u.group}\" isn't a VPN group: ${builtins.concatStringsSep ", " d.vpn.groupNames} (vpn.groups adds more)"
    ) config.wireguardUsers;

  # The nodes: an odd number of masters (etcd needs a majority of them up, so
  # 2 masters survive no more failures than 1), one clusterInit.
  nodeChecks =
    let
      masterCount = builtins.length (nodesLib.masters config);
      inits = lib.filter (n: n.clusterInit) nodes;
    in
    # (No nodes at all is fine: the template before you add yours.)
    [
      (check (nodes == [ ] || masterCount > 0) "nodes: at least one node needs master = true")
      (check (masterCount == 0 || lib.mod masterCount 2 == 1)
        "nodes: use an odd number of masters (1, 3, 5, ...), not ${toString masterCount}: etcd needs a majority of them up, so ${toString masterCount} masters survive no more failures than ${toString (masterCount - 1)}"
      )
      (check (
        builtins.length inits <= 1
      ) "nodes: clusterInit = true on one master only (the one that has the cluster)")
    ]
    ++ map (n: check n.master "nodes.${n.hostname}: clusterInit = true needs master = true") inits;

  # Where the core services run, natively (gateway.node, pihole.node,
  # vpn.node, monitoring.node): one of your nodes, with the fixed address
  # the LAN reaches it at where something points there.
  coreChecks =
    let
      named = lib.filter (s: config.${s}.node != null) coreServices;
      addressCheck =
        service: why:
        let
          n = coreNodeOf service;
        in
        check (
          n == null || n.address != null
        ) "${service}.node: give ${n.hostname} its fixed address (nodes.${n.hostname}.address): ${why}";
    in
    map (
      s:
      check (d.isNode
        config.${s}.node
      ) "${s}.node = \"${config.${s}.node}\" isn't one of your nodes: use one of ${nodeNames}"
    ) named
    ++ lib.optionals (!d.kube) (
      lib.optional (config.gateway.node != null) (
        addressCheck "gateway" "your router forwards 80 and 443 there, and Pi-hole points every app's name there"
      )
      ++ lib.optional (config.vpn.enable && config.vpn.node != null) (
        addressCheck "vpn" "your router forwards WireGuard's port (UDP 51820) there"
      )
      # Pi-hole on the first master with the gateway is the check above.
      ++ lib.optional (
        config.pihole.enable && (config.pihole.node != null || config.gateway.node != null)
      ) (addressCheck "pihole" "your devices (and VPN clients) use it as their DNS server")
    );

  # Backups: Longhorn's target, and where per-app backups go.
  s3 = url: builtins.match "s3://([^@/]+)@([^/]+)/?(.*)" url; # bucket, region, path
  nfs = builtins.match "nfs://([^:/]+):(/.*)" config.backups.target; # server, path

  backupChecks =
    let
      b = config.backups;
    in
    [
      (check (!b.enable || s3 b.target != null || nfs != null)
        "backups.target must look like s3://<bucket>@<region>/<path> or nfs://<host>:/<path>, got \"${b.target}\""
      )
      (check (!(b.enable && b.offsite.enable) || (nfs != null && s3 b.offsite.target != null))
        "backups.offsite needs an nfs:// backups.target and an s3://<bucket>@<region>/<path> offsite.target"
      )
      (check (!b.apps.enable || s3 b.target != null || (b.offsite.enable && s3 b.offsite.target != null))
        "backups.apps needs an S3 target: backups.target (or backups.offsite.target) = s3://<bucket>@<region>/<path>"
      )
      (check (!(b.appendOnly && b.enable && s3 b.target != null))
        "backups.appendOnly: Longhorn deletes its old backups itself, so its S3 key must be able to delete. Back Longhorn up to an nfs:// target with the off-site copy (protected), or leave appendOnly off and protect the bucket with Object Lock (docs/backups.md)"
      )
      (check (!b.appendOnly || b.apps.enable || (b.enable && b.offsite.enable))
        "backups.appendOnly protects per-app backups (backups.apps) and the off-site copy (backups.offsite): turn one of them on"
      )
    ];

  ddnsChecks = map (
    r:
    check (net.inDomain r.zone r.name) "cloudflare.ddns.records: ${r.name} isn't in its zone ${r.zone}: set the record's zone to the domain it's in, or fix its name"
  ) d.ddns.records;

  ssoChecks =
    let
      known = [
        "id"
        "name"
        "redirectURIs"
        "public"
        "namespace"
      ];
      ids = map (c: c.id or "?") d.sso.clients;
    in
    lib.optionals config.sso.enable (
      lib.concatMap (
        c:
        let
          id = c.id or "?";
        in
        [
          (check (names.isDnsLabel id) "sso.clients: id \"${id}\" must be lowercase letters, digits and dashes (it names the client's Secret, sso-<id>)")
        ]
        ++ map (
          k:
          check false "sso.clients.${id}.${k}: unknown setting (known: ${builtins.concatStringsSep ", " known})"
        ) (lib.subtractLists known (builtins.attrNames c))
      ) d.sso.clients
      ++ map (id: check false "sso.clients: the id \"${id}\" is used more than once") (
        lib.attrNames (lib.filterAttrs (_: same: builtins.length same > 1) (builtins.groupBy (id: id) ids))
      )
      ++ [
        (check (!(builtins.elem d.adminLogin.clientId ids))
          "sso.clients: \"${d.adminLogin.clientId}\" is the client of nixlab's login in front of the web UIs (adminLogin): pick another id"
        )
      ]
    );

  # The platform's web UIs (webUis): each one's level and login, from its
  # settings (gitops.ui, longhorn.ui, ...; certManager.caPage).
  #   on               whether what it shows runs
  #   unauthenticated  it has no login of its own: nixlab's login with
  #                    single sign-on, otherwise only the admin group over
  #                    the VPN, never public without the login
  #   groups           its VPN groups when it falls back to "vpn"
  webUiSpecs = {
    argocd = {
      on = d.argocd;
      setting = "gitops.ui";
      cfg = config.gitops.ui;
      unauthenticated = false;
      groups = [ "admin" ];
    };
    longhorn = {
      on = d.layers.longhorn;
      setting = "longhorn.ui";
      cfg = config.longhorn.ui;
      unauthenticated = true;
      groups = [ "admin" ];
    };
    prometheus = {
      on = config.monitoring.enable && d.kube;
      setting = "monitoring.prometheus.ui";
      cfg = config.monitoring.prometheus.ui;
      unauthenticated = true;
      groups = [ "admin" ];
    };
    alertmanager = {
      on = config.monitoring.enable && d.kube;
      setting = "monitoring.alertmanager.ui";
      cfg = config.monitoring.alertmanager.ui;
      unauthenticated = true;
      groups = [ "admin" ];
    };
    # Only a public certificate: every VPN user may fetch it.
    ca = {
      on = d.layers.certManager && !d.cloudflare;
      setting = "certManager.caPage";
      cfg = config.certManager.caPage;
      unauthenticated = false;
      groups = null;
    };
  };
  # The enabled VPN users by the identity single sign-on gives them
  # (several devices may share one): [{ name; admin; }] each (adminLogin).
  adminLoginIdentities = lib.mapAttrs (_: map (u: removeAttrs u [ "id" ])) (
    builtins.groupBy (u: u.id) (
      lib.mapAttrsToList (name: u: {
        inherit name;
        id = d.sso.identityOf name u;
        admin = (u.group or null) == "admin";
      }) (lib.filterAttrs (_: u: u.enabled or false) d.wireguardUsers)
    )
  );
  # The login works with single sign-on (Dex), behind Traefik (a forward-auth
  # middleware) with HTTPS (its cookie is Secure).
  loginAvailable =
    d.features.sso && d.layers.ingress && d.layers.certManager && d.ingressImplementation == "traefik";
  webUiOf =
    name: s:
    let
      inherit (s) cfg;
      asked = cfg.login or null;
      wantsLogin = s.unauthenticated && (if asked == null then loginAvailable else asked);
      # "lan" can't be enforced through the tunnel (the internet comes in
      # from the master's own address), nor by Cilium's gateway without its
      # second address (lanGatewayIp, or on one machine): the VPN instead,
      # or nothing. (Only a "lan" you set meets their checks.)
      lanOk =
        d.layers.ingress
        && !config.tunnel.enable
        && !(d.ingressImplementation == "cilium" && (d.single || d.ipPools.lanGateway == null));
      fallback = if d.layers.vpn && d.layers.certManager then "vpn" else "none";
      exposure =
        if !(s.on && cfg.enable) then
          "none"
        else if cfg.exposure != null then
          cfg.exposure
        else if lanOk && (!s.unauthenticated || wantsLogin) then
          "lan"
        else
          fallback;
    in
    {
      enable = exposure != "none";
      host = "${name}.${config.domain}";
      inherit exposure;
      inherit (s) setting;
      vpnGroups =
        if (cfg.vpnGroups or null) != null then
          cfg.vpnGroups
        else if exposure == "vpn" then
          s.groups
        else
          null;
      # Only where the login can be: asked for without it, it isn't (and
      # webUiChecks refuse the setting, and public without it).
      login = wantsLogin && loginAvailable && d.exposure.routed exposure;
    };
  webUiChecks = lib.concatLists (
    lib.mapAttrsToList (
      name: s:
      let
        ui = d.webUis.${name};
        asked = lib.defaultTo false (s.cfg.login or null);
        what = "${s.setting}.exposure = ${builtins.toJSON ui.exposure}";
      in
      lib.optionals ui.enable (
        map (m: check false m) (
          d.exposure.errors "${s.setting}.exposure" ui.exposure
          ++ d.exposure.vpnGroupErrors s.setting ui.exposure ui.vpnGroups
        )
        ++ [
          # No login of its own: anyone who reaches it can use it.
          (check (!(s.unauthenticated && ui.exposure == "public" && !ui.login))
            "${what}: ${name} has no login of its own (${
              if name == "longhorn" then
                "anyone could delete your volumes and backups"
              else if name == "alertmanager" then
                "anyone could silence your alerts"
              else
                "anyone could read your metrics"
            }), so it's never public without nixlab's login: put it behind the login (sso.enable, with Traefik), or use \"lan\" or \"vpn\""
          )
          (check (
            !asked || d.features.sso
          ) "${s.setting}.login needs single sign-on (sso.enable = true): the login is Dex's")
          (check (!asked || d.ingressImplementation == "traefik")
            "${s.setting}.login needs ingress.implementation = \"traefik\" (the login is a Traefik middleware): with Cilium's gateway, use exposure = \"vpn\""
          )
          (check (!asked || d.exposure.routed ui.exposure)
            "${s.setting}.login is for exposure \"lan\" or \"public\" (it's ${builtins.toJSON ui.exposure}): the VPN already lets in only its users"
          )
        ]
      )
    ) webUiSpecs
  );

  # The services' addresses. One machine: all on the node's own address
  # (k3s' load balancer); otherwise MetalLB's, from vars.nix.
  singleAddress = if theSingleNode != null then theSingleNode.address else null;
  orSingle = ip: if singleAddress != null then singleAddress else ip;
in
{
  options = {
    # (Each one only read for its assertion and message: no submodule to
    # evaluate per check.)
    assertions = mkOption {
      type = types.listOf types.raw;
      default = [ ];
      internal = true;
      description = "Checks across settings, each { assertion; message; }: when the assertion is false, the message (naming the setting) is a vars.nix mistake (_nixlab.derived.errors).";
    };
    warnings = mkOption {
      type = types.listOf types.str;
      default = [ ];
      internal = true;
      description = "Settings that work but likely don't do what you want: mkNixlab warns about each (modules/vars).";
    };

    _nixlab.derived = {
      errors = strs "Every vars.nix mistake nixlab can detect: the failed assertions (and, put first by modules/vars, the values of the wrong type). Nothing renders or builds while there is one.";

      # Settings, as the modules read them.
      domain = str "domain.";
      upstreamDns = str "upstreamDns.";
      wireguardUsers = raw "wireguardUsers (unset settings left out).";
      gitRepository = str "gitRepository: the repository Argo CD or Flux syncs from.";
      renderedBranch = str "renderedBranch: CI renders the manifests into it.";

      cloudflare = bool "Cloudflare is on: Let's Encrypt, public DNS records, DDNS. Off: an internal CA.";
      lan.subnet = str "The LAN; VPN groups' default access is derived from it.";

      vpn = {
        subnet = str "The VPN's subnet, a /24: the server is .1, clients get .2 to .254.";
        groups = raw "The VPN groups: vpn.groups, merged over nixlab's (admin, family, friends, guests).";
        dns = nullStr "The DNS server VPN clients use: Pi-hole, or your router without it. Without Kubernetes, Pi-hole runs on the master, reached through the tunnel at the VPN server's address.";
        network = str "The subnet's own address.";
        serverIp = str "The VPN server's address (.1).";
        address = function types.str "The subnet's nth address.";
        groupNames = strs "The VPN groups' names: nixlab's and vpn.groups' own.";
        addressesOf = function (types.listOf types.str) "The VPN addresses of the enabled users in these groups.";
        errors = strs "The VPN's mistakes (users' addresses and groups).";
      };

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

      gitopsEngine = str "The GitOps controller: \"argocd\" or \"flux\". Only with layers.gitops.";
      argocd = bool "Argo CD deploys.";
      flux = bool "Flux deploys.";

      networkStack = str "The pod network and load balancer (network/): network.stack.";
      ingressImplementation = str "What serves the Gateway API (ingress/): ingress.implementation.";
      networkPolicies = bool "Apps are isolated from each other by NetworkPolicies (lib/apps/isolation.nix): networkPolicies.enable, with Kubernetes.";
      apiServer = nullStr "The first master's fixed address (Cilium reaches the API server there).";
      storageClass = str "The storage class persistent volumes use.";
      isNode = function types.bool "Whether a setting naming a node (nas.node, ups.node, tailscale.routers) names one: its key in nodes, or its hostname.";

      # The edge proxy: HAProxy at nginxIp, in front of the gateway. It shares
      # port 443 between HTTPS (routed to the gateway by the TLS server name)
      # and the Telegram proxy, and forwards raw TCP ports to your services.
      # The gateway then only listens inside the cluster and gets each
      # client's real address over the PROXY protocol.
      edge = {
        enable = bool "The edge proxy runs: edge.enable, or with the Telegram proxy.";
        domains = strs "Domains whose HTTPS goes to the gateway, with all their subdomains: domain and edge.domains.";
        tcp = value (types.attrsOf types.str) "Raw TCP: port -> service address and port.";
      };

      # Who can reach an app (docs/adding-charts.md, "Who can reach an app"):
      #   public  anyone: no allow-list, a public DNS record (DDNS) with Cloudflare
      #   lan     your LAN and the VPN: an allow-list by client address, no public record
      #   vpn     only VPN users (vpnGroups: only those groups'): no gateway route,
      #           served by the VPN's own Caddy at its address (platform/vpn/caddy.nix;
      #           natively the gateway's Caddy, only to the VPN), no public record
      #   none    no route at all
      # Every route says its level in an annotation; Pi-hole's ExternalDNS
      # publishes public and lan ones.
      exposure = {
        levels = strs "The levels.";
        routed = function types.bool "The levels the gateway routes.";
        annotation = str "The annotation every route says its level in.";
        vpnSources = function (types.listOf types.str) "What \"vpn\" lets in: every VPN user, or with vpnGroups only those groups' enabled users (by their VPN addresses).";
        default = function types.str "An app's level when it doesn't say: public for a host under one of edge.domains (other domains the gateway serves, e.g. a public website; not domain itself), lan otherwise.";
        of = function (types.functionTo types.raw) "An app's level: its own, else the default for its host.";
        errors = function (types.functionTo (types.listOf types.str)) "What's wrong with a level, as messages about `what` (an app's name).";
        vpnGroupErrors = function (types.functionTo (types.functionTo (types.listOf types.str))) "What's wrong with vpnGroups (null: every VPN user) at a level.";
        certName = function types.str "The Kubernetes Secret (and cert-manager Certificate) of a vpn host's certificate, in the VPN's namespace: \"vault.example.org\" -> \"vpn-vault-example-org\".";
      };

      # Cloudflare DDNS: nixlab's records (vpn., signal., telegram., VPN-only
      # names, public apps) plus yours, kept pointed at the public IP.
      ddns = {
        records = value (types.listOf types.raw) "Your records (cloudflare.ddns.records): { name; proxied; ip; zone; }, a name in another zone being that zone's apex unless zone says otherwise.";
        recordFor = function types.raw "A public app's record: its host at the public IP, not proxied (the gateway serves its own certificate), in the zone it's under (domain, or the edge.domains entry).";
        merge = function (types.listOf types.raw) "nixlab's records, then yours: one per name (yours win).";
        enable = bool "The DDNS job runs (Cloudflare and cloudflare.ddns.enable).";
        publicIp = nullStr "cloudflare.publicIp: a static IP, written instead of looked up.";
      };

      # The gateway (Gateway API): one Gateway that every app's route attaches
      # to. Each HTTPS host gets its own listener, named here, and a
      # certificate (from cert-manager) named after it.
      gateway = {
        name = str "The Gateway's name.";
        namespace = str "Its namespace.";
        listener = function types.str "A host's HTTPS listener: \"app.example.org\" -> \"https-app-example-org\".";
        passthroughListener = function types.str "A host's TLS passthrough listener.";
        podCidr = str "The pod network: the edge proxy's PROXY protocol is trusted from it.";
        lanName = str "With Cilium's gateway, lan apps' routes attach to a second Gateway at its own address (lanGatewayIp), which only the lan sources reach (core/gateway lanSources).";
        serviceLb = bool "k3s' own service load balancer (servicelb) gives services their addresses: flannel without MetalLB. It masquerades every connection to its pod's address, so the gateway can't see who's connecting through it.";
      };

      k3s = {
        stableNodePasswords = bool "Workers present the k3s token as their node password, so the server still accepts a reinstalled worker.";
        leaderElection = value (types.nullOr (types.attrsOf types.str)) "Longer control-plane leader election: { leaseDuration; renewDeadline; }.";
        deadNodeTolerationSeconds = value types.ints.unsigned "How long pods stay on a node that stopped answering.";
      };

      # Single sign-on: Dex as the OIDC provider at https://auth.<domain>,
      # inside the VPN pod. VPN users are signed in by their VPN address (Caddy
      # vouches for them); apps register as clients.
      sso = {
        host = str "Dex's host.";
        issuer = str "The OIDC issuer.";
        clients = value (types.listOf types.raw) "Extra OIDC clients for your apps: [ { id; name ? id; redirectURIs; public ? false; namespace ? id; } ]. A client that isn't public gets a generated secret.";
        identityOf = function (types.functionTo types.str) "The identity a VPN user signs in as (wireguardUsers.<name>.ssoUser, default their name): what the VPN's Caddy vouches for to Dex.";
        reservedUsers = strs "Local admin accounts apps make (Nextcloud's, Forgejo's): no VPN user's identity.";
        valueName = function types.str "A confidential client's secret: one generated value, in the Secret sso-<id> (key client-secret) in the client's namespace, for the app, and in dex-client-<id> (key client-secret; in wireguard-secrets, key secretKey, in labs from before) for Dex, which reads it from its environment (secretEnv).";
        secretName = function types.str "The client's Secret.";
        secretKey = function types.str "Its key in wireguard-secrets (labs from before: new clients get dex-client-<id>).";
        secretEnv = function types.str "Dex's environment variable for it.";
      };

      # Built-in optional apps. The core platform works without them.
      features = {
        sso = bool "Single sign-on (OIDC, Dex) with zero-click login over the VPN.";
        signalProxy = bool "The catalog's Signal proxy, which the platform wires in (DNS records, the edge proxy, Secrets). It needs a public certificate and DNS: Cloudflare only.";
        telegramProxy = bool "The catalog's fake-TLS MTProto (Telegram) proxy on port 443, behind the edge proxy.";
        statusPage = bool "A status page with a monitor per app (Gatus), at status.<domain>.";
      };

      # The platform's web UIs and the internal CA's page, on Kubernetes
      # (modules/k8s/platform/core/web-uis.nix, platform/dns/ca-page.nix).
      # Longhorn's, Prometheus' and Alertmanager's have no login of their
      # own: behind nixlab's (adminLogin) on "lan" with single sign-on,
      # otherwise "vpn" for the admin group, never "public" without it.
      webUis = raw "By UI (argocd, longhorn, prometheus, alertmanager, ca): { enable; host; exposure; vpnGroups; login; setting; }: whether it's routed, at which host, its level, the VPN groups it lets in (exposure = \"vpn\"), whether it's behind the login, and where it's set.";
      adminLogin = raw "The login in front of the web UIs without their own (sso.enable): { enable; name; host; exposure; clientId; emails; sharedAdminIdentities; }: oauth2-proxy at https://admin-login.<domain>, a client of Dex, letting in the admin group's VPN users (by the email single sign-on gives them), never an identity a user outside the admin group shares (sharedAdminIdentities: those, by identity, with the users sharing them).";

      backups = raw "backups, with the target parsed: isS3, isNfs, nfsServer, nfsPath, offsiteParsed, needsS3Keys, s3EndpointInUse, appsRepository, s3Location, etcdSnapshots, needsMaintenance, keysFile, errors.";
      monitoring = raw "monitoring (unset settings left out).";

      namespaces = value (types.attrsOf types.str) "The platform's namespaces.";
      ipPools = {
        metallb = str "MetalLB's (or Cilium's) address pool: metallbPool.";
        nginxExternal = nullStr "The gateway's address.";
        pihole = nullStr "Pi-hole's.";
        wireguard = nullStr "The VPN's.";
        lanGateway = nullStr "Cilium's gateway: the lan apps' Gateway.";
      };
      piholeIp = nullStr "Pi-hole's address.";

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
      tls = {
        defaultIssuer = str "The issuer every Certificate uses: Let's Encrypt with Cloudflare, otherwise the internal homelab CA.";
        stagingIssuer = str "Let's Encrypt's staging issuer.";
      };
    };
  };

  config = {
    # The nightly upgrade reboots a node (a new kernel or initrd) only inside
    # rebootWindow: a node whose turn starts outside it won't reboot by
    # itself.
    warnings =
      let
        au = config.autoUpgrade;
        lower = nodesLib.minutesOf au.rebootWindow.lower;
        upper = nodesLib.minutesOf au.rebootWindow.upper;
        inside =
          m:
          if lower < upper then
            lower < m && m < upper
          # Across midnight.
          else
            m > lower || m < upper;
        pad = n: lib.fixedWidthString 2 "0" (toString n);
        clock = m: "${pad (m / 60)}:${pad (lib.mod m 60)}";
        outside = lib.filter (s: !inside s.minute) (
          lib.imap0 (i: n: {
            inherit (n) hostname;
            minute = nodesLib.upgradeStart config i;
          }) (nodesLib.upgradeOrder config)
        );
      in
      # The login in front of the web UIs lets in the admin group's VPN users.
      lib.optional (d.adminLogin.enable && d.adminLogin.emails == [ ])
        "the web UIs behind the login (${
          lib.concatStringsSep ", " (
            lib.mapAttrsToList (_: ui: ui.setting) (lib.filterAttrs (_: ui: ui.enable && ui.login) d.webUis)
          )
        }) let in the admin group's VPN users, and it has none: give yourself a VPN user in it (nixlab add-wg-user <name> --group admin)"
      # An admin's identity shared with a device outside the admin group:
      # left out of the login (it fails closed), so say why.
      ++ lib.optionals d.adminLogin.enable (
        lib.mapAttrsToList (
          id: users:
          "the login in front of the web UIs leaves out the single sign-on identity \"${id}\": it's shared by ${lib.concatStringsSep ", " users} (wireguardUsers.<name>.ssoUser, or the user's name), not all of them in the admin group, so none of them gets in. Give the admin devices an ssoUser of their own"
        ) d.adminLogin.sharedAdminIdentities
      )
      ++
        lib.optional (au.enable && au.mode == "nightly" && au.allowReboot && outside != [ ])
          "autoUpgrade: the nightly upgrade of ${
            lib.concatMapStringsSep ", " (s: "${s.hostname} (at ${clock s.minute})") outside
          } starts outside rebootWindow (${au.rebootWindow.lower} to ${au.rebootWindow.upper}): a node reboots for a new kernel only inside it, so ${
            if lib.length outside == 1 then "it doesn't reboot by itself" else "they don't reboot by themselves"
          }. A smaller spacingMinutes (now ${toString au.spacingMinutes}) or a wider rebootWindow fixes it.";

    assertions =
      backupChecks
      ++ vpnChecks
      ++ nodeChecks
      ++ (
        let
          cilium = d.networkStack == "cilium";
        in
        [
          (check (
            !(cilium && d.layers.metallb)
          ) "network.stack = \"cilium\": leave metallb off (Cilium gives services their addresses)")
          # Cilium hands out services' addresses from metallbPool (cilium-app.nix):
          # without one, no service gets an address. On one machine they are the
          # node's own address, which only k3s' load balancer (flannel's) serves.
          (check (!(cilium && d.single))
            "network.stack = \"cilium\" doesn't work with profile = \"single\": services are on the node's address, which Cilium's load balancer can't hand out. Use the default network stack (flannel) on one machine"
          )
          (check (!(cilium && !d.single && d.ipPools.metallb == ""))
            "network.stack = \"cilium\" needs metallbPool: Cilium gives services (nginxIp, piholeIp, wireguardIp) their addresses from it"
          )
          (check (!(cilium && d.apiServer == null))
            "network.stack = \"cilium\" needs the first master's fixed address (nodes.<name>.address): Cilium replaces kube-proxy and reaches the API server there"
          )
          (check (
            d.ingressImplementation != "cilium" || cilium
          ) "ingress.implementation = \"cilium\" needs network.stack = \"cilium\"")
          (check (!(d.ingressImplementation == "cilium" && d.edge.enable))
            "edge.enable doesn't work with ingress.implementation = \"cilium\" (the edge proxy sends the PROXY protocol, which Cilium's gateway doesn't take)"
          )
        ]
      )
      ++ need "apps.signal-proxy" d.features.signalProxy [
        "ingress"
        "certManager"
      ]
      ++ [
        (check (
          !(appOn "signal-proxy") || d.cloudflare
        ) "apps.signal-proxy needs Cloudflare (cloudflare.enable): a public certificate and DNS name")
      ]
      # The identity single sign-on gives a VPN user (default: their name);
      # several devices may share one. Not an apps' local admin's name.
      ++ lib.mapAttrsToList (
        name: u:
        check (!(builtins.elem u.ssoUser d.sso.reservedUsers))
          "wireguardUsers.${name}.ssoUser = \"${toString u.ssoUser}\": that's the name apps give their local admin (${builtins.concatStringsSep ", " d.sso.reservedUsers}): pick another"
      ) config.wireguardUsers
      ++ need "backups.enable" config.backups.enable [ "longhorn" ]
      ++ need "sso.enable" d.features.sso [
        "vpn"
        "certManager"
      ]
      ++ ssoChecks
      ++ webUiChecks
      ++ need "edge.enable" d.edge.enable [ "ingress" ]
      ++ need "apps.telegram-proxy" d.features.telegramProxy [ "ingress" ]
      ++ need "statusPage.enable" d.features.statusPage [ "ingress" ]
      ++ lib.optionals d.single [
        (check (builtins.length nodes == 1)
          "profile = \"single\" is for one node: nodes has ${toString (builtins.length nodes)}. Use profile = \"cluster\", or keep one node"
        )
        (check (theSingleNode == null || theSingleNode.address != null)
          "profile = \"single\": give the node its fixed address (nodes.${theSingleNode.hostname}.address): every service is reached there"
        )
        (check (!d.edge.enable)
          "edge.enable needs its own address: not with profile = \"single\". Turn it off (edge.enable = false), or use profile = \"cluster\""
        )
        (check (
          !d.layers.metallb
        ) "profile = \"single\": leave metallb off (services are on the node's address)")
      ]
      # The services' fixed addresses, on several machines (on one, they're
      # the node's own: the checks above).
      ++ lib.optionals (!d.single) [
        (check (!((d.layers.ingress || (d.kube && config.tunnel.enable)) && config.nginxIp == null)) (
          if d.layers.ingress then
            "nginxIp: give the gateway its address (from metallbPool): every app's HTTPS is reached there (and the tunnel forwards to it). Or turn the gateway off (ingress.enable = false)"
          else
            "nginxIp: give the gateway its address (from metallbPool): the tunnel forwards to it. Or turn the tunnel off (tunnel.enable = false)"
        ))
        (check (!(d.layers.pihole && config.piholeIp == null))
          "piholeIp: give Pi-hole its address (from metallbPool): your LAN's and the VPN's DNS server. Or turn Pi-hole off (pihole.enable = false)"
        )
        (check (!(d.layers.vpn && config.wireguardIp == null))
          "wireguardIp: give the VPN its address (from metallbPool): your router forwards WireGuard's port there. Or turn the VPN off (vpn.enable = false)"
        )
      ]
      ++ ddnsChecks
      # Both scripts that read the window (nixpkgs' and the gate's) take
      # lower == upper for a window across midnight: every minute but that one.
      ++ (
        let
          w = config.autoUpgrade.rebootWindow;
        in
        [
          (check (w.lower != w.upper)
            "autoUpgrade.rebootWindow: lower and upper are both \"${w.lower}\": give the window a length (it may cross midnight: lower = \"23:00\", upper = \"02:00\")"
          )
        ]
      )
      ++ [
        (check
          (
            !(config.monitoring.enable && config.monitoring.alerts.telegram.enable)
            || config.monitoring.alerts.telegram.chatId != 0
          )
          "monitoring.alerts.telegram: give it the chat's ID (chatId): message your bot, then open https://api.telegram.org/bot<token>/getUpdates"
        )
      ]
      ++ map (m: check false m) (d.exposure.errors "statusPage" config.statusPage.exposure)
      ++ (
        let
          ip = d.ipPools.lanGateway;
        in
        map
          (
            n:
            check (
              ip == null || n.ip != ip
            ) "lanGatewayIp (${ip}) is also ${n.name}: give the lan gateway an address of its own"
          )
          [
            {
              name = "nginxIp";
              ip = d.ipPools.nginxExternal;
            }
            {
              name = "piholeIp";
              ip = d.ipPools.pihole;
            }
            {
              name = "wireguardIp";
              ip = d.ipPools.wireguard;
            }
          ]
      )
      ++ [
        (check (
          !config.ups.enable || d.isNode config.ups.node
        ) "ups.node must be the node the UPS is plugged into: one of ${nodeNames}")
        # (rathole needs somewhere to connect to.)
        (check (!config.tunnel.enable || config.tunnel.server != "")
          "tunnel.enable needs tunnel.server: the VPS's address and the tunnel's control port, like vps.example.com:2333"
        )
      ]
      # Without Kubernetes, Pi-hole points every app's name at the gateway's
      # node (the first master unless gateway.node says otherwise, which has
      # its own check below).
      ++ lib.optional (!d.kube && config.pihole.enable && config.gateway.node == null) (
        let
          first = nodesLib.firstMaster config;
        in
        check (first == null || first.address != null)
          "pihole.enable without Kubernetes: give the first master its fixed address (nodes.${first.hostname}.address): Pi-hole points every app's name there"
      )
      ++ coreChecks
      ++ map (
        r: check (d.isNode r) "tailscale.routers: \"${r}\" isn't one of your nodes: use one of ${nodeNames}"
      ) config.tailscale.routers
      ++ (
        let
          inherit (config) nas;
          minDisks =
            {
              single = 1;
              mirror = 2;
              raidz1 = 3;
              raidz2 = 4;
            }
            .${nas.pool.layout} or 0;
        in
        lib.optionals nas.enable (
          [
            (check (d.isNode nas.node) "nas.node must be the node with the NAS disks: one of ${nodeNames}")
            (check (minDisks != 0) "nas.pool.layout must be single, mirror, raidz1 or raidz2")
            (check (minDisks == 0 || builtins.length nas.pool.disks >= minDisks)
              "nas.pool.layout = \"${nas.pool.layout}\" needs at least ${toString minDisks} disks in nas.pool.disks"
            )
          ]
          ++ lib.concatLists (
            lib.mapAttrsToList (
              name: s:
              map (
                u:
                check (builtins.elem u nas.users) "nas.shares.${name}: \"${u}\" isn't in nas.users: add it there, or remove it from the share"
              ) (s.users ++ s.readOnlyUsers)
            ) nas.shares
          )
          ++ map (
            u:
            check (
              names.isUnixName u && u != "root"
            ) "nas.users: \"${u}\" must be lowercase letters, digits and - (and not root)"
          ) nas.users
        )
      );

    _nixlab.derived = {
      errors = failed config.assertions;

      inherit (config)
        domain
        upstreamDns
        gitRepository
        renderedBranch
        ;
      wireguardUsers = withoutNulls config.wireguardUsers;

      cloudflare = config.cloudflare.enable;
      lan.subnet = config.lan.subnet;

      vpn = {
        inherit (config.vpn) subnet;
        groups = lib.recursiveUpdate defaultGroups (withoutNulls config.vpn.groups);
        dns =
          if !config.pihole.enable then
            config.upstreamDns
          else if d.kube then
            d.ipPools.pihole
          # Natively, Pi-hole on the VPN's node is reached through the
          # tunnel, at the server's address; on another node, at its own.
          else if d.core.vpn.node != null && d.core.pihole.node != d.core.vpn.node then
            d.core.pihole.address
          else
            d.vpn.serverIp;
        network = net.network d.vpn.subnet;
        serverIp = d.vpn.address 1;
        address = net.host d.vpn.subnet;
        groupNames =
          lib.attrNames defaultGroups
          ++ lib.attrNames (removeAttrs config.vpn.groups (lib.attrNames defaultGroups));
        addressesOf =
          groups:
          lib.concatMap (u: lib.optional (u.enabled && builtins.elem u.group groups) u.ip) (
            lib.attrValues config.wireguardUsers
          );
        errors = failed vpnChecks;
      };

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

      gitopsEngine = config.gitops.engine;
      argocd = d.layers.gitops && d.gitopsEngine == "argocd";
      flux = d.layers.gitops && d.gitopsEngine == "flux";

      networkStack = config.network.stack;
      ingressImplementation = config.ingress.implementation;
      networkPolicies = config.networkPolicies.enable && d.kube;
      apiServer =
        let
          first = nodesLib.firstMaster config;
        in
        if first == null then null else first.address;
      storageClass = if d.layers.longhorn then "longhorn" else "local-path";
      isNode = nodesLib.isNode config;

      edge = {
        enable = config.edge.enable || d.features.telegramProxy;
        domains = [ config.domain ] ++ config.edge.domains;
        inherit (config.edge) tcp;
      };

      exposure = {
        levels = [
          "public"
          "lan"
          "vpn"
          "none"
        ];
        routed = level: level == "public" || level == "lan";
        annotation = "nixlab.dev/exposure";
        vpnSources = groups: if groups == null then [ d.vpn.subnet ] else d.vpn.addressesOf groups;
        default =
          host:
          if host != null && builtins.any (dom: net.inDomain dom host) config.edge.domains then
            "public"
          else
            "lan";
        of = host: level: if level == null then d.exposure.default host else level;
        errors =
          what: level:
          if !(builtins.elem level d.exposure.levels) then
            [
              "${what}: exposure must be \"public\", \"lan\", \"vpn\" or \"none\", not ${builtins.toJSON level}"
            ]
          else if level == "vpn" && !(d.layers.vpn || d.nativeVpn) then
            [
              "${what}: exposure = \"vpn\" serves it only through the VPN, which is off: turn the VPN on (vpn.enable = true), or use \"lan\""
            ]
          # Natively, the gateway's Caddy serves vpn apps at the VPN server's
          # address: one machine.
          else if level == "vpn" && d.nativeVpn && d.core.vpn.node != d.core.gateway.node then
            [
              "${what}: exposure = \"vpn\" without Kubernetes is served by the gateway's Caddy at the VPN server's address, so the VPN and the gateway must run on one node: set vpn.node and gateway.node to the same node (the VPN is on ${toString d.core.vpn.node}, the gateway on ${toString d.core.gateway.node}), or use \"lan\""
            ]
          else if level == "vpn" && d.kube && !d.layers.certManager then
            [
              "${what}: exposure = \"vpn\" needs cert-manager (certManager.enable = true) for its certificate at the VPN"
            ]
          else
            [ ];
        vpnGroupErrors =
          what: level: groups:
          if groups == null then
            [ ]
          else if level != "vpn" then
            [
              "${what}: vpnGroups only applies with exposure = \"vpn\" (it's ${builtins.toJSON level}): remove it, or set exposure = \"vpn\""
            ]
          else if groups == [ ] then
            [
              "${what}: vpnGroups = [ ] would let nobody in: leave it out for every VPN user, or name groups"
            ]
          else
            map (
              g:
              "${what}: vpnGroups: \"${toString g}\" isn't a VPN group: ${builtins.concatStringsSep ", " d.vpn.groupNames} (vpn.groups adds more)"
            ) (lib.filter (g: !builtins.elem g d.vpn.groupNames) groups);
        certName = host: "vpn-" + names.slug host;
      };

      ddns = {
        records = map (r: {
          inherit (r) name proxied ip;
          zone =
            if r.zone != null then
              r.zone
            else if net.inDomain config.domain r.name then
              config.domain
            else
              r.name;
        }) config.cloudflare.ddns.records;
        recordFor =
          host:
          let
            zones = lib.filter (dom: net.inDomain dom host) ([ config.domain ] ++ config.edge.domains);
          in
          {
            name = host;
            proxied = false;
            ip = null;
            zone = if zones == [ ] then host else builtins.head zones;
          };
        merge =
          own:
          let
            ours = map (r: r.name) d.ddns.records;
          in
          lib.filter (r: !builtins.elem r.name ours) own ++ d.ddns.records;
        enable = d.cloudflare && config.cloudflare.ddns.enable;
        inherit (config.cloudflare) publicIp;
      };

      gateway = {
        name = "nixlab";
        namespace = d.namespaces.gateway;
        listener = host: "https-" + names.slug host;
        passthroughListener = host: "tls-" + names.slug host;
        podCidr = "10.42.0.0/16";
        lanName = "nixlab-lan";
        serviceLb = d.networkStack == "flannel" && !d.layers.metallb;
      };

      k3s = {
        inherit (config.k3s) stableNodePasswords leaderElection deadNodeTolerationSeconds;
      };

      sso = {
        host = "auth.${config.domain}";
        issuer = "https://auth.${config.domain}";
        clients = withoutNulls config.sso.clients;
        # (u as the modules have it: a setting left unset is absent.)
        identityOf =
          name: u:
          let
            id = u.ssoUser or null;
          in
          if id == null then name else id;
        reservedUsers = [
          "admin"
          "nixlab"
        ];
        valueName = id: "sso_${names.snake id}_client_secret";
        secretName = id: "sso-${id}";
        secretKey = id: "sso-${id}-client-secret";
        secretEnv = id: "SSO_${names.envName id}_CLIENT_SECRET";
      };

      webUis = lib.mapAttrs webUiOf webUiSpecs;
      adminLogin =
        let
          behind = lib.filter (ui: ui.enable && ui.login) (lib.attrValues d.webUis);
        in
        {
          enable = behind != [ ];
          name = "admin-login";
          host = "admin-login.${config.domain}";
          # Whoever reaches a UI behind it must reach it: public as soon as
          # one of them is.
          exposure = if lib.any (ui: ui.exposure == "public") behind then "public" else "lan";
          clientId = "admin-login";
          # The admin group's enabled VPN users, as single sign-on names them
          # (the VPN's Caddy vouches for <ssoUser>@auth.<domain>). Fails
          # closed: an identity any enabled user outside the admin group
          # shares (several devices may sign in as one ssoUser) is left out,
          # or that device would get in as the admin (sharedAdminIdentities
          # warns).
          emails = map (id: "${id}@${d.sso.host}") (
            lib.attrNames (lib.filterAttrs (_: users: lib.all (u: u.admin) users) adminLoginIdentities)
          );
          # Such identities: { <ssoUser> = [ the users sharing it ]; }.
          sharedAdminIdentities = lib.mapAttrs (_: users: map (u: u.name) users) (
            lib.filterAttrs (
              _: users: lib.any (u: u.admin) users && !(lib.all (u: u.admin) users)
            ) adminLoginIdentities
          );
        };

      features = lib.mapAttrs (_: on: on && d.kube) {
        sso = config.sso.enable;
        signalProxy = appOn "signal-proxy" && d.cloudflare;
        telegramProxy = appOn "telegram-proxy";
        statusPage = config.statusPage.enable;
      };

      backups =
        let
          b = withoutNulls config.backups;
        in
        b
        // {
          isS3 = s3 b.target != null;
          isNfs = nfs != null;
          nfsServer = if nfs != null then builtins.elemAt nfs 0 else null;
          nfsPath = if nfs != null then builtins.elemAt nfs 1 else null;
          offsiteParsed = s3 b.offsite.target;
          # S3 keys are needed for an S3 target or the off-site copy.
          needsS3Keys = b.enable && (s3 b.target != null || b.offsite.enable);
          # Endpoint for whichever S3 the keys belong to ("" = AWS).
          s3EndpointInUse = if s3 b.target != null then b.s3Endpoint else b.offsite.s3Endpoint;
          # Where per-app backups go: a restic repository per volume under
          # <target>/volsync/, on the S3 target, or the off-site one.
          appsRepository =
            let
              t = d.backups.s3Location;
            in
            if t == null then
              null
            else
              {
                base = "s3:${t.host}/${t.root}/volsync";
                inherit (t) region;
              };
          # The S3 bucket nixlab's S3 backups go to: the target, or the off-site
          # one (null: neither is S3).
          s3Location =
            let
              t =
                if s3 b.target != null then
                  {
                    p = s3 b.target;
                    e = b.s3Endpoint;
                  }
                else if b.offsite.enable && s3 b.offsite.target != null then
                  {
                    p = s3 b.offsite.target;
                    e = b.offsite.s3Endpoint;
                  }
                else
                  null;
              bucket = builtins.elemAt t.p 0;
              region = builtins.elemAt t.p 1;
              path = builtins.elemAt t.p 2;
            in
            if t == null then
              null
            else
              {
                inherit bucket region path;
                endpoint = t.e;
                host = if t.e == "" then "s3.${region}.amazonaws.com" else t.e;
                # <bucket>/<path>
                root = lib.concatStringsSep "/" (
                  lib.filter (x: x != "") [
                    bucket
                    path
                  ]
                );
              };
          # k3s' etcd snapshots to S3 (backups.etcd): with embedded etcd (not
          # SQLite: profile = "single") and an S3 location; null otherwise.
          etcdSnapshots =
            let
              t = d.backups.s3Location;
              # k3s takes the endpoint as host[:port], and plain HTTP apart.
              m = builtins.match "(https?)://([^/]+)/?" t.endpoint;
            in
            if b.etcd.enable && (b.enable || b.apps.enable) && t != null && d.kube && !d.single then
              {
                inherit (t) bucket region;
                folder = lib.concatStringsSep "/" (
                  lib.filter (x: x != "") [
                    t.path
                    "etcd"
                  ]
                );
                endpoint =
                  if t.endpoint == "" then
                    ""
                  else if m == null then
                    t.endpoint
                  else
                    builtins.elemAt m 1;
                insecure = m != null && builtins.elemAt m 0 == "http";
                inherit (b.etcd) schedule retain;
              }
            else
              null;
          # The master's backup maintenance (nixos/cluster/backup-safety.nix):
          # restic check, what's off-site, pruning with appendOnly.
          needsMaintenance =
            b.apps.enable || (b.enable && b.offsite.enable) || d.backups.etcdSnapshots != null;
          # The secrets/k8s/ file with the cluster's S3 keys, which the master
          # reads too (without appendOnly): per-app backups' shared one, or
          # Longhorn's.
          keysFile =
            if b.apps.enable then
              "_shared/backup-credentials"
            else if d.backups.needsS3Keys then
              "longhorn-system/backup-s3"
            else
              null;
          # Configuration mistakes; the backups module refuses to render with any.
          errors = failed backupChecks;
        };
      monitoring = withoutNulls config.monitoring;

      namespaces = {
        dns = "dns-system";
        pihole = "pihole-system";
        gateway = "gateway-system";
        metallb = "metallb-system";
        longhorn = "longhorn-system";
        wireguard = "wireguard-system";
        signalProxy = "signal-proxy";
        telegramProxy = "telegram-proxy";
        statusPage = "status";
        monitoring = "monitoring";
      };

      ipPools = {
        metallb = config.metallbPool;
        nginxExternal = orSingle config.nginxIp;
        pihole = orSingle config.piholeIp;
        wireguard = orSingle config.wireguardIp;
        lanGateway = config.lanGatewayIp;
      };
      piholeIp = d.ipPools.pihole;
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
          i = import ../../lib/images.nix { inherit lib; };
        in
        (i.imageParts i.images.pihole).version;
      defaultReplicas = 1;
      tls = {
        defaultIssuer = if d.cloudflare then "letsencrypt-prod" else "homelab-ca";
        stagingIssuer = "letsencrypt-staging";
      };
    };
  };
}
