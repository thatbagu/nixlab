# An app from a Compose file (docker-compose.yml), as one nixlab.webApp:
# `service` is the app (its route, its port), the other services run next
# to it in the same pod and reach each other by their names, as in Compose
# (their names point at 127.0.0.1, so two services can't use one port).
# Named volumes become backed-up volumes; bind mounts, `build` and
# `env_file` aren't supported (each says what to do instead), nor are
# Compose keys nixlab can't carry over (privileged, network_mode, ...:
# `check` below lists what it reads and what it ignores).
#   { nixlab, ... }: nixlab.composeApp {
#     name = "paperless"; file = ./paperless/docker-compose.yml;
#     service = "webserver"; volumeSizes.data = "10Gi";
#   }
#
# Split by concern: parse.nix reads the Compose file and interpolates its
# variables; service.nix reads and checks a service's fields; kubernetes.nix
# and native.nix build the two runtimes' results.
{
  lib,
  vars,
  common,
  nativeSettings,
  webApp,
}:

{
  name,
  file, # the Compose file
  service ? null, # the service the route goes to (default: the only one with ports)
  port ? null, # its port (default: the container side of its first ports entry)
  host ? "${name}.${vars.domain}",
  namespace ? name,
  volumeSizes ? { }, # { db = "5Gi"; }: per named volume (default 1Gi)
  runtime ? "kubernetes", # or "native": under Podman on `node`
  ...
}@args:
let
  # Settings the Compose file gives.
  given = lib.filter (k: args ? ${k}) [
    "image"
    "command"
    "args"
    "storage"
  ];
in
assert common.runtimeChecks {
  who = "nixlab.composeApp ${name}";
  inherit runtime args;
};
assert lib.assertMsg (given == [ ])
  "nixlab.composeApp ${name}: image, command and args come from the Compose file, and its volumes are its named volumes (volumeSizes): remove ${lib.concatStringsSep ", " given}";
# A module (it needs pkgs to read the file), returned inside imports:
# app modules return attrsets.
{
  # (listed for the tools: lib/build/apps-data.nix)
  nixlab.composeApps = [ name ];
  imports = [
    (
      { pkgs, ... }:
      let
        parsed = import ./parse.nix {
          inherit
            lib
            pkgs
            common
            file
            name
            ;
          env = args.env or { };
        };
        inherit (parsed) fail known services;

        withPorts = lib.attrNames (lib.filterAttrs (_: s: (s.ports or [ ]) != [ ]) services);
        main =
          if service != null then
            service
          else if lib.length withPorts == 1 then
            lib.head withPorts
          else
            fail "say which service is the app (service = \"...\"; services with ports: ${lib.concatStringsSep ", " withPorts})";
        mainService =
          services.${main}
            or (fail "no service ${main} in ${toString file}: service is one of ${lib.concatStringsSep ", " (lib.attrNames services)}");

        svcFns = import ./service.nix {
          inherit
            lib
            common
            services
            fail
            main
            known
            name
            ;
        };
        inherit (svcFns)
          containerPort
          volumesOf
          named
          check
          extraHostsOf
          ;

        appPort =
          if port != null then
            port
          else if (mainService.ports or [ ]) != [ ] then
            containerPort (lib.head mainService.ports)
          else
            fail "service ${main} has no ports: set port";

        others = lib.filter (svc: svc != main) (lib.attrNames services);
        mainVolumes = volumesOf main;
        # Every service's extra_hosts (one network: the pod's, or the app
        # container's, which the others join).
        extraHosts = lib.concatMap extraHostsOf (lib.attrNames services);
      in
      assert check main;
      # Natively, check every service's volumes now (the render itself only
      # needs the route), so a bind mount is refused as on Kubernetes.
      if runtime == "native" then
        builtins.deepSeq (map volumesOf (lib.attrNames services)) (
          import ./native.nix {
            inherit
              lib
              common
              nativeSettings
              args
              name
              namespace
              host
              port
              services
              main
              mainService
              others
              appPort
              extraHosts
              svcFns
              ;
          }
        )
      else
        import ./kubernetes.nix {
          inherit
            lib
            common
            webApp
            args
            name
            namespace
            host
            volumeSizes
            services
            main
            mainService
            others
            mainVolumes
            named
            appPort
            svcFns
            ;
        }
    )
  ];
}
