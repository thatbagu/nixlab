# modules/nixos/base/node.nix and modules/k8s/nixidy.nix derive their
# native/, platform/core/ and apps/ imports from the directory tree
# (lib.modulesIn: architecture-direction.md step B) instead of a hand-kept
# list. This catches what a hand list could silently get wrong and
# modulesIn alone can't (it would repeat its own bug): a module file added
# to one of those folders but not reaching either file's `imports` (an
# unrelated mock file would still make `imports` non-empty), and a module
# imported twice (anywhere in the list, not only from these folders).
{
  expect,
  is,
  lib,
}:

let
  modulesIn = import ../../lib/helpers/modules-in.nix { inherit lib; };
  core = import ../../modules/core { inherit lib; };

  # The expected module files on disk, reimplemented independently of
  # modulesIn (so a bug shared by both wouldn't hide): every immediate
  # ".nix" file and "<name>/default.nix" folder, "_"-prefixed ones skipped.
  expectedIn =
    dir:
    lib.pipe (builtins.readDir dir) [
      (lib.filterAttrs (
        n: t:
        !lib.hasPrefix "_" n
        && (
          (t == "regular" && lib.hasSuffix ".nix" n)
          || (t == "directory" && builtins.pathExists (dir + "/${n}/default.nix"))
        )
      ))
      lib.attrNames
      (lib.sort lib.lessThan)
    ];

  nativeDir = ../../modules/nixos/native;
  platformCoreDir = ../../modules/k8s/platform/core;
  appsDir = ../../modules/k8s/apps;

  # node.nix's and nixidy.nix's real `imports`, called with just enough
  # (lazily, so nothing beyond `imports` is ever forced) to read that one
  # attribute. node.nix reaches lib/helpers/modules-in.nix directly (its
  # own comment), so it needs no mock beyond the SSO/VPN/monitoring
  # aspects and provider folders it already reads from disk; nixidy.nix's
  # imports also touch `unfinished`/`catalogApps.modules`/`core.gitops`/
  # `core.network`, mocked through `nixlab`. (DNS and the gateway are in
  # neither: they're on the top-level evaluation, tests/unit/core-dns.nix
  # and tests/unit/core-gateway.nix.)
  nodeImports =
    (import ../../modules/nixos/base/node.nix {
      inherit lib;
      hostname = null;
      userVars = null;
      nodeVars = null;
    }).imports;
  nixidyImports =
    (import ../../modules/k8s/nixidy.nix {
      inherit lib;
      vars = null;
      config = { };
      appsDir = null;
      nixlab = {
        inherit modulesIn core;
        unfinished = [ ];
        catalogApps.modules = [ ];
      };
    }).imports;

  # How many of `imports` (path values; a non-path entry, like the
  # `throwIf` wrapper, compares false to every path and never matches) are
  # exactly this one path.
  countOf = imports: p: lib.count (i: i == p) imports;
  noDoubleImports =
    imports:
    let
      paths = lib.filter (i: builtins.isPath i) imports;
    in
    lib.length paths == lib.length (lib.unique paths);
in
{
  module-imports = expect "module-imports" [
    (is
      (
        expectedIn nativeDir == [
          "apps"
        ]
      )
      "modules/nixos/native/: apps on disk (a file added here is also expected below; the native Caddy gateway moved to modules/core/gateway/caddy, WireGuard to modules/core/vpn/wireguard, monitoring's native module to modules/core/monitoring/prometheus)"
    )
    (is
      (
        expectedIn platformCoreDir == [
          "app-backups.nix"
          "backups.nix"
          "edge.nix"
          "longhorn.nix"
          "metallb.nix"
          "monitoring.nix"
          "secrets.nix"
          "sso.nix"
          "web-uis.nix"
        ]
      )
      "modules/k8s/platform/core/: its 9 files on disk (a file added here is also expected below; the gateway's dispatcher moved to modules/core/gateway/dispatcher.nix, on the top-level evaluation: tests/unit/core-gateway.nix)"
    )
    (is (
      expectedIn appsDir == [
        "auth.nix"
        "status-page.nix"
      ]
    ) "modules/k8s/apps/: auth.nix, status-page.nix on disk (a file added here is also expected below)")
    (is (lib.all (n: countOf nodeImports (nativeDir + "/${n}") == 1) (
      expectedIn nativeDir
    )) "node.nix imports every modules/nixos/native/ module exactly once")
    (is (lib.all (n: countOf nixidyImports (platformCoreDir + "/${n}") == 1) (
      expectedIn platformCoreDir
    )) "nixidy.nix imports every modules/k8s/platform/core/ module exactly once")
    (is (lib.all (n: countOf nixidyImports (appsDir + "/${n}") == 1) (
      expectedIn appsDir
    )) "nixidy.nix imports every modules/k8s/apps/ module exactly once")
    (is (noDoubleImports nodeImports) "node.nix's imports has no path twice")
    (is (noDoubleImports nixidyImports) "nixidy.nix's imports has no path twice")
  ];
}
