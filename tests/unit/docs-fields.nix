# Every platform service and interface has docs (lib/catalog.nix's
# catalog/docs/ is checked by its own loader instead: a missing one is just
# no prose, not an error). A full coverage check (which definition maps to
# which doc) is a separate, bigger change; this is the cheap guard: nothing
# builds or boots, only the docs fields themselves are forced.
{
  lib,
  expect,
  is,
  labs,
}:

let
  # Every platform service named after its file (modules/k8s/nixidy.nix's
  # imports), each declaring config.docs.services.<name>
  # (modules/k8s/interface.nix has the option). The default lab's already
  # fully evaluated render (every test reads narrow paths off it the same
  # way: labs.nix), so reading .docs here forces nothing extra.
  platformNames = [
    "longhorn"
    "metallb"
    "gateway"
    "secrets"
    "edge"
    "backups"
    "app-backups"
    "monitoring"
    "web-uis"
    "ca-page"
    "cert-manager"
    "ddns"
    "externaldns"
    "pihole"
    "vpn"
  ];

  platformDocs = labs.default.nixidyEnv.config.docs.services;

  platformChecks = lib.concatMap (
    name:
    let
      d = platformDocs.${name} or null;
    in
    [
      (is (d != null)
        "platform service ${name} (modules/k8s/interface.nix docs.services.${name}): missing docs; set docs.services.${name}.summary in its file"
      )
    ]
    ++ lib.optional (d != null) (
      is (d.summary != "") "platform service ${name}: docs.services.${name}.summary is empty"
    )
  ) platformNames;

  # Every interface (core services behind one, and the Kubernetes
  # backends): a plain `{ lib }: { ...; docs = { summary; switch; }; }`,
  # not part of the render's module system.
  interfaceFiles = {
    core-dns = ../../modules/core/dns;
    core-status = ../../modules/core/status;
    core-gateway = ../../modules/core/gateway;
    core-vpn = ../../modules/core/vpn;
    core-monitoring = ../../modules/core/monitoring;
    gitops = ../../modules/k8s/backends/gitops;
    network = ../../modules/k8s/backends/network;
  };

  switchType = lib.types.submodule {
    options = {
      kind = lib.mkOption {
        type = lib.types.enum [
          "live"
          "downtime"
          "reinstall"
        ];
      };
      how = lib.mkOption { type = lib.types.str; };
      test = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
      };
    };
  };
  interfaceDocsType = lib.types.submodule {
    options = {
      summary = lib.mkOption { type = lib.types.str; };
      switch = lib.mkOption { type = switchType; };
    };
  };

  # Typed (lib.types): a missing or malformed field throws the module
  # system's own clear error, naming the option path.
  checkedInterfaceDocs =
    shown: raw:
    (lib.evalModules {
      modules = [
        {
          options.docs = lib.mkOption { type = interfaceDocsType; };
          config.docs = raw;
        }
      ];
    }).config.docs;

  interfaceChecks = lib.concatMap (
    name:
    let
      raw = (import interfaceFiles.${name} { inherit lib; }).docs or null;
    in
    if raw == null then
      [
        (is false "interface ${name} (${
          toString interfaceFiles.${name}
        }): missing docs; set docs = { summary; switch; }")
      ]
    else
      let
        checked = checkedInterfaceDocs name raw;
      in
      [
        (is (checked.summary != "") "interface ${name}: docs.summary is empty")
        # Forcing .kind (and .test, nullable) is what makes lib.evalModules
        # check the enum and the type (a bad one throws its own clear error
        # naming docs.switch.kind, before this check's message would show).
        (is (
          lib.elem checked.switch.kind [
            "live"
            "downtime"
            "reinstall"
          ]
          && (checked.switch.test == null || checked.switch.test != "")
        ) "interface ${name}: docs.switch.kind is unset")
        (is (checked.switch.how != "") "interface ${name}: docs.switch.how is empty")
      ]
  ) (lib.attrNames interfaceFiles);
in
{
  docs-fields = expect "docs-fields" (platformChecks ++ interfaceChecks);
}
