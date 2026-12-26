# Shared helpers and checks for modules/vars/derived/*.nix (split from the
# old modules/vars/derived.nix). Moved verbatim: every name a topic file
# `inherit`s from here is the same expression it always was, just no longer
# duplicated per file. See default.nix for the overall split.
{
  lib,
  config,
  # The shared library (lib/).
  nixlab,
  ...
}:

let
  inherit (lib) mkOption types;
  inherit (nixlab) net names;
  nodesLib = nixlab.nodes;
  inherit (nixlab.attrs) withoutNulls;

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
    "dns"
    "vpn"
    "monitoring"
  ];
  coreOn = {
    gateway = true;
    dns = config.dns.enable;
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
  # admin reaches only its group's allowedNetworks (plus the DNS server and
  # the VPN proxy): family the LAN, friends and guests apps through the VPN
  # proxy. admin is never restricted (its allowedNetworks isn't used).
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

  # Where the core services run, natively (gateway.node, dns.node,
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
        addressCheck "gateway" "your router forwards 80 and 443 there, and the DNS server points every app's name there"
      )
      ++ lib.optional (config.vpn.enable && config.vpn.node != null) (
        addressCheck "vpn" "your router forwards WireGuard's port (UDP 51820) there"
      )
      # The DNS server on the first master with the gateway is the check above.
      ++ lib.optional (config.dns.enable && (config.dns.node != null || config.gateway.node != null)) (
        addressCheck "dns" "your devices (and VPN clients) use it as their DNS server"
      )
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
  # settings (gitops.ui, storage.longhorn.ui, ...; certManager.caPage).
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
      on = d.layers.storage;
      setting = "storage.longhorn.ui";
      cfg = config.storage.longhorn.ui;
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
  # The login works with single sign-on (Authelia or Dex), behind Traefik
  # (a forward-auth middleware) with HTTPS (its cookie is Secure).
  loginAvailable =
    d.features.sso && d.layers.ingress && d.layers.certManager && d.gatewayImplementation == "traefik";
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
        && !(d.gatewayImplementation == "cilium" && (d.single || d.ipPools.lanGateway == null));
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
          ) "${s.setting}.login needs single sign-on (sso.enable = true): the login is a client of it")
          (check (!asked || d.gatewayImplementation == "traefik")
            "${s.setting}.login needs gateway.implementation = \"traefik\" (the login is a Traefik middleware): with Cilium's gateway, use exposure = \"vpn\""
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
  inherit
    mkOption
    types
    net
    names
    nodesLib
    withoutNulls
    d
    value
    function
    bool
    str
    nullStr
    strs
    raw
    check
    failed
    need
    nodes
    nodeNames
    coreServices
    coreOn
    coreNodeOf
    appOn
    theSingleNode
    defaultGroups
    vpnChecks
    nodeChecks
    coreChecks
    s3
    nfs
    backupChecks
    ddnsChecks
    ssoChecks
    webUiSpecs
    adminLoginIdentities
    loginAvailable
    webUiOf
    webUiChecks
    singleAddress
    orSingle
    ;
}
