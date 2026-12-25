# Any Helm chart as an app, wired up like nixlab.webApp: a route at `host`
# to the chart's Service (the gateway serves it, with a certificate), and
# per-app backups of the volumes you name. `volumes`: nixlab makes their
# claims and gives each to the chart through a value of its (the catalog's
# chart entries: the chart makes no volume of its own). The chart: pin it in charts/
# (docs/adding-charts.md) and pass charts.<repo>.<chart>.
#   { charts, nixlab, ... }: nixlab.chartApp {
#     name = "gitea"; chart = charts.gitea.gitea;
#     values = { ... }; host = "git.${nixlab.vars.domain}";
#     service = "gitea-http"; port = 3000; backupClaims = [ "data-gitea-0" ];
#   }
{
  lib,
  vars,
  common,
  isolate,
}:

{
  name,
  chart,
  values ? { },
  namespace ? name,
  host ? null, # null: no route (cluster-internal)
  service ? name, # the chart's Service the route sends traffic to
  port ? 80, # its port
  backupClaims ? [ ], # PersistentVolumeClaims to back up (per-app backups)
  # { data = { size = "1Gi"; value ? "persistence.existingClaim"; claim ?
  # "<name>-data"; backup ? true; create ? true; }; }: nixlab's claims
  # (labelled nixlab.dev/volume), each set as the chart's `value` (a values
  # path; null: a name the chart generates, a StatefulSet's), backed up but
  # with backup = false; create = false: made elsewhere (the runtime
  # switch's: modules/apps/handover/app.nix)
  volumes ? { },
  syncWave ? 4,
  extraResources ? [ ], # more Kubernetes objects (attrsets) for this app
  exposure ? null, # as nixlab.webApp's
  vpnGroups ? null, # as nixlab.webApp's
  allowFrom ? [ ], # as nixlab.webApp's
  calls ? [ ], # as nixlab.webApp's
  isolation ? true, # as nixlab.webApp's
}:
let
  inherit (import ../helpers/names.nix { inherit lib; }) dnsLabel;
  vols = lib.mapAttrsToList (n: v: {
    name = n;
    claim = v.claim or (dnsLabel "${name}-${n}");
    value = v.value or null;
    backup = v.backup or true;
    create = v.create or true;
    inherit (v) size;
  }) volumes;
  claimValues = lib.foldl' lib.recursiveUpdate { } (
    map (v: lib.setAttrByPath (lib.splitString "." v.value) v.claim) (
      lib.filter (v: v.value != null) vols
    )
  );
  claimObjects = map (v: {
    apiVersion = "v1";
    kind = "PersistentVolumeClaim";
    metadata = {
      name = v.claim;
      inherit namespace;
      labels = {
        "app.kubernetes.io/name" = name;
        "nixlab.dev/volume" = v.name;
      };
    };
    spec = {
      accessModes = [ "ReadWriteOnce" ];
      storageClassName = vars.storageClass;
      resources.requests.storage = v.size;
    };
  }) (lib.filter (v: v.create) vols);
  routing = common.routeFor {
    inherit
      name
      namespace
      host
      exposure
      vpnGroups
      ;
    backend = {
      name = service;
      inherit port;
    };
  };
in
{
  applications.${name} = {
    inherit namespace syncWave;
    helm.releases.${name} = {
      inherit chart;
      values = lib.recursiveUpdate values claimValues;
    };
    yamls = map builtins.toJSON (
      routing.objects
      ++ isolate.policies {
        inherit
          name
          namespace
          routing
          isolation
          allowFrom
          ;
      }
      ++ claimObjects
      ++ extraResources
    );
  };
  nixlab.gateway = routing.gateway;
  nixlab.isolation = isolate.entry {
    inherit
      name
      namespace
      isolation
      allowFrom
      calls
      ;
  };
  # Its claims, for the render's check (modules/k8s/handover.nix): its
  # workloads mount them, and the chart makes none of its own.
  nixlab.chartClaims = lib.optionalAttrs (vols != [ ]) { ${name} = map (v: v.claim) vols; };
  # Keyed by "<namespace>/<claim>" (nixlab.backupVolumes).
  nixlab.backupVolumes = lib.listToAttrs (
    map (claim: lib.nameValuePair "${namespace}/${claim}" { inherit namespace claim; }) backupClaims
    ++ map (
      v:
      lib.nameValuePair "${namespace}/${v.claim}" {
        inherit namespace;
        inherit (v) claim;
        # The volume's repository, the same both runtimes use, also for a
        # name the chart generates.
        repo = "${namespace}-${dnsLabel "${name}-${v.name}"}";
      }
    ) (lib.filter (v: v.backup) vols)
  );
}
