# tools/data/catalog-migrate.nix: what nixlab doctor finds in a catalog entry of
# your own still written with native.state, stateMap or noBackup, and what
# doctor --fix can mechanically rewrite as volumes.
{
  expect,
  is,
}:

let
  m = import ../../tools/data/catalog-migrate.nix { };

  simple = ''
    { lib, images, ... }:

    let
      port = 8080;
      stateMap."/var/lib/whoami" = "/data";
    in
    {
      meta = { category = "Testing"; };
      native = {
        inherit port;
        state = {
          "/var/lib/whoami" = "1Gi";
        };
        nixos = app: { services.whoami.enable = true; };
      };
      kubernetes = app: { image = "whoami:1"; };
      inherit stateMap;
    }
  '';

  nativeOnly = ''
    {
      meta = { category = "Testing"; };
      native = {
        port = 80;
        state = { "/var/lib/app" = "2Gi"; };
        noBackup = [ "/var/lib/app" ];
      };
    }
  '';

  # Several volumes, `state` built as a function of `app`: not one literal
  # volume, so doctor --fix leaves it for you (nextcloud.nix before v0.35.0
  # had exactly this shape).
  multiVolume = ''
    { lib, ... }:
    {
      native = {
        state = app: {
          "/a" = "1Gi";
          "/b" = "2Gi";
        };
        noBackup = [ "/b" ];
      };
      kubernetes = app: { image = "x"; };
    }
  '';

  # stateMap read again elsewhere (vaultwarden.nix and uptime-kuma.nix
  # before v0.35.0, in their `parity`): a rewrite can't follow that use, so
  # it's left for you even though `state` itself is one literal volume.
  stateMapElsewhere = ''
    { lib, ... }:
    let
      stateMap."/a" = "/data";
    in
    {
      native = {
        state = { "/a" = "1Gi"; };
      };
      kubernetes = app: { image = "x"; };
      inherit stateMap;
      parity.native = config: {
        dataFolder = stateMap.${"/a"} or "/a";
      };
    }
  '';

  withMigrate = ''
    { lib, ... }:
    {
      native = { state = { "/a" = "1Gi"; }; };
      kubernetes = app: { image = "x"; };
      stateMap."/a" = "/b";
      migrate = {
        toKubernetes = "echo";
        toNative = "echo";
      };
    }
  '';

  alreadyMigrated = ''
    { lib, ... }:
    {
      native = { port = 80; };
      kubernetes = app: { image = "x"; };
      volumes.data = { size = "1Gi"; native = "/var/lib/app"; };
    }
  '';

  simpleResult = m.migrate simple;
  nativeOnlyResult = m.migrate nativeOnly;
in
{
  catalog-migrate = expect "catalog-migrate" [
    (is (
      simpleResult.detected && simpleResult.fixable && simpleResult.name == "var-lib-whoami"
    ) "a literal state, stateMap and its inherit: fixable, named after the claim it already had")
    (is (
      let
        t = simpleResult.newText;
      in
      !(m.count "stateMap" t > 0)
      && !(m.count "noBackup" t > 0)
      && !(m.count "state" t > 0)
      && (m.matchOnce ''volumes\.var-lib-whoami'' t) != null
      && (m.matchOnce ''kubernetes = "/data";'' t) != null
    ) "its newText: no stateMap/state left, and volumes.var-lib-whoami with both paths")
    (is (
      !(m.migrate simpleResult.newText).detected
    ) "migrating its own newText again finds nothing left to do")
    (is (
      nativeOnlyResult.detected
      && nativeOnlyResult.fixable
      && nativeOnlyResult.name == "var-lib-app"
      && (m.matchOnce "backup = false;" nativeOnlyResult.newText) != null
      && (m.matchOnce "kubernetes" nativeOnlyResult.newText) == null
    ) "native-only, with noBackup: fixable, backup = false, no kubernetes line (nothing to say)")
    (is (
      let
        r = m.migrate multiVolume;
      in
      r.detected && !r.fixable
    ) "state built as a function of app (more than one volume): detected, left for you")
    (is (
      let
        r = m.migrate stateMapElsewhere;
      in
      r.detected && !r.fixable
    ) "stateMap read again in parity: detected, left for you (a rewrite can't follow that use)")
    (is (
      let
        r = m.migrate withMigrate;
      in
      r.detected && !r.fixable && (m.matchOnce "catalog/handover" r.reason) != null
    ) "migrate of its own: left for you, pointed at catalog/handover/<name>.nix")
    (is (!(m.migrate alreadyMigrated).detected) "an entry already on volumes: nothing to report")
  ];
}
