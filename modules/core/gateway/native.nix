# The gateway without Kubernetes: Caddy on gateway.node
# (modules/nixos/native/gateway), a site per route with a matcher for who
# it lets in, certificates from Let's Encrypt over Cloudflare's DNS
# (security.acme) or Caddy's internal CA, its automatic redirect from
# HTTP. The vpn routes are sites too, answered at the VPN server's address
# on the same node (vars/derived.nix exposure.errors). Apps with auth =
# true go through the login first (Caddy's forward_auth to oauth2-proxy on
# the same node), which is a route of its own at login.<domain>, as on
# Kubernetes. No edge proxy.
{ lib }:

let
  status = import ../status { inherit lib; };
  login = import ./login.nix { inherit lib; };
  # oauth2-proxy on the gateway's node: where Caddy reaches it.
  loginAt = {
    address = "127.0.0.1";
    port = 4180;
  };
in
{
  name = "Caddy natively (a site per route)";

  enable = derived: !derived.kube;

  # Every native app with a host and a route (exposure = "none": no route,
  # no name, no certificate), then the status page (core/status/) and, with
  # apps behind it, the login (oauth2-proxy on the gateway's node, as
  # reachable as the most reachable of them), proxied to where the
  # gateway's node reaches them (localhost for its own).
  routes =
    {
      derived,
      nixidy,
      userVars,
      # net: kubernetes.nix's only (a route's Service target); native apps'
      # targets are addresses, never cluster DNS.
      ...
    }:
    let
      addressOf = status.implementations.native.addressOf { inherit derived userVars; };
      inherit (status.implementations.native) web;
      page = status.page userVars;
      apps = lib.filter (a: a.host != null && a.exposure != "none") (
        lib.attrValues nixidy.nixlab.nativeApps
      );
      protected = lib.filter (a: a.auth) apps;
    in
    map (a: {
      inherit (a)
        host
        exposure
        vpnGroups
        responseHeaders
        ;
      app = a.name;
      inherit (a) auth;
      setting = "${a.name}: exposure";
      platform = false;
      upstream = {
        app = a.name;
        inherit (a) port;
      };
      target = "${addressOf a}:${toString a.port}";
    }) apps
    ++ lib.optional (status.implementations.native.enable { inherit userVars; }) {
      inherit (page) host exposure;
      app = "status";
      vpnGroups = null;
      responseHeaders = { };
      auth = false;
      setting = "statusPage.exposure";
      platform = false;
      upstream = {
        app = "status";
        inherit (web) port;
      };
      target = "${web.address}:${toString web.port}";
    }
    ++ lib.optional (protected != [ ]) {
      host = login.host derived;
      exposure = login.exposure (map (a: a.exposure) protected);
      app = "oauth2-proxy";
      vpnGroups = null;
      responseHeaders = { };
      auth = false;
      setting = "oauth2-proxy: exposure";
      platform = false;
      upstream = {
        app = "oauth2-proxy";
        inherit (loginAt) port;
      };
      target = "${loginAt.address}:${toString loginAt.port}";
    };

  # The shared ranges, then this machine itself (Caddy sees each client's
  # own address: no proxy in front of it; VPN users arrive with their own
  # addresses).
  lanSources =
    _:
    { lan, vpn }:
    [
      lan
      vpn
      "127.0.0.1/8"
      "::1"
    ];

  # Always HTTPS: Caddy's internal CA without Cloudflare.
  tls = _: true;

  # (No edge proxy natively.)
  edge = _: false;

  # A native app's routeRules (rules.nix), each backend at the native app
  # it names, where the gateway's node reaches it; none without them, or
  # for one plain rule (its responseHeaders do), or the status page's.
  rules =
    {
      derived,
      nixidy,
      userVars,
      ...
    }:
    r:
    let
      gatewayRules = import ./rules.nix { inherit lib; };
      addressOf = status.implementations.native.addressOf { inherit derived userVars; };
      apps = nixidy.nixlab.nativeApps;
      a = apps.${r.app} or null;
      n = gatewayRules.normalize {
        inherit (a) namespace;
        rules = gatewayRules.withBackend {
          inherit (a) name;
          port = 80;
        } a.routeRules;
      };
      # (One that isn't is native-apps.nix's error, which stops first.)
      targetOf =
        b:
        if apps ? ${b.app} then
          "${addressOf apps.${b.app}}:${toString apps.${b.app}.port}"
        else
          throw "nixlab: ${r.host}: backendRefs ${b.app} isn't a native app";
    in
    if a == null || a.host != r.host || a.routeRules == null || gatewayRules.plain n.rules then
      null
    else
      map (rule: rule // { backends = map (b: b // { target = targetOf b; }) rule.backends; }) n.rules;
}
