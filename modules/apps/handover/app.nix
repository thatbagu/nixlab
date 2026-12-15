# The declarative runtime switch on the platform's side (modules/apps/handover
# has the names and the scripts): which apps get it, and its Kubernetes
# objects, the same for an app from an image, a NixOS image or a Helm chart:
# the app's claims and, while it runs on Kubernetes, the takeover as a Job
# that runs before the app's workload exists (a sync wave of its own: Argo
# CD's within the app, Flux's dependsOn; without GitOps the master holds the
# app's manifest back: modules/nixos/cluster/bootstrap.nix); once it runs
# natively, the retire step as a Job next to its kept claims. Nothing in the
# app's own pods. (The node's side: modules/nixos/native/apps.)
{ lib, vars }:

let
  h = import ./default.nix { inherit lib; };
  inherit (import ../../../lib/images.nix { inherit lib; }) images;
  inherit (import ../../../lib/names.nix { inherit lib; }) dnsLabel;
  repo = vars.backups.appsRepository;
  # A name made from an object's spec: a changed one is a new object (a
  # Job's spec can't change).
  hashed =
    prefix: spec:
    dnsLabel "${prefix}-${
      builtins.substring 0 8 (builtins.hashString "sha256" (builtins.toJSON spec))
    }";
in
rec {
  # The names and an app's volumes (modules/apps/handover), for nixlab.app.
  inherit (h) volumesOf claimOf repoOf;
  # The data goes through per-app backups' S3 bucket: without it, there's
  # no way across.
  transport = vars.backups.apps.enable && repo != null;
  # The bucket's keys and restic's password, in each app's namespace
  # (platform/core/secrets.nix).
  secretName = "nixlab-handover";
  # Where the volumes are mounted in its Jobs.
  mountRoot = "/nixlab-handover";
  # Argo CD's sync wave of the takeover and the claims, within the app:
  # after the CRDs (-2: modules/k8s/nixidy.nix crds-first), before the rest
  # of the app (0).
  wave = "-1";

  # An app's handover (nixlab.handovers), or null when it has none: no
  # Kubernetes, no transport, no volume with a native path, `fresh`, or no
  # node known for its native side (`node`, or the NAS).
  #   volumes    h.volumesOf's, by name (those without a native path stay
  #              on Kubernetes: not handed over)
  #   claims     { <volume> = "<claim>"; }: a chart's own name for one (a
  #              StatefulSet's generated name), else <app>-<volume>
  #   convert    h.convertOf's, or null
  #   owner      natively, a container's uid (its data is its)
  #   kubeOwner  on Kubernetes, who restored data is given to unless a
  #              volume says (the script's `owner`)
  #   kubeNode   on Kubernetes, the node it's pinned to
  entryOf =
    {
      name,
      namespace ? name,
      runtime,
      node ? null,
      stateOn ? "node",
      volumes,
      claims ? { },
      convert ? null,
      keepOldData ? true,
      fresh ? false,
      nixos ? null,
      image ? null,
      owner ? null,
      kubeOwner ? "",
      kubeNode ? null,
    }:
    let
      handed = lib.filter (v: v.native != null) (lib.attrValues volumes);
      on = vars.kube && transport && !fresh && handed != [ ] && (node != null || stateOn == "nas");
    in
    if !on then
      null
    else
      {
        inherit
          name
          namespace
          runtime
          node
          stateOn
          keepOldData
          nixos
          image
          owner
          kubeOwner
          kubeNode
          convert
          ;
        inherit (repo) base;
        marker = h.markerOf { inherit namespace name; };
        oldRepo = h.oldRepoOf { inherit namespace name; };
        paths = map (
          v:
          v
          // {
            volume = v.name;
            claim = claims.${v.name} or (h.claimOf name v.name);
            repo = h.repoOf {
              inherit namespace name;
              volume = v.name;
            };
            convert = convert != null && lib.elem v.name convert.volumes;
          }
        ) handed;
      };

  # A volume's data directory in the Jobs' pods, and who restored data is
  # given to there.
  kubeDirOf = p: h.under "${mountRoot}/${p.claim}" p.subPath.kubernetes;
  kubeOwnerOf = entry: p: if p.owner.kubernetes != null then p.owner.kubernetes else entry.kubeOwner;
  # What a volume's snapshot leaves out: its own exclusions, and what its
  # conversion's dump replaces.
  excludeOf = entry: p: p.exclude ++ lib.optionals p.convert entry.convert.exclude;

  # The volumes, at /nixlab-handover/<claim>.
  mountsOf =
    entry:
    map (p: {
      name = p.claim;
      mountPath = "${mountRoot}/${p.claim}";
    }) entry.paths;
  podVolumesOf =
    entry:
    map (p: {
      name = p.claim;
      persistentVolumeClaim.claimName = p.claim;
    }) entry.paths;
  # As root: restored files keep their owners, and a volume may be given
  # to the app's user.
  asRoot = {
    runAsUser = 0;
    runAsGroup = 0;
    runAsNonRoot = false;
    allowPrivilegeEscalation = false;
  };
  resources = {
    requests = {
      cpu = "10m";
      memory = "64Mi";
    };
    limits.memory = "1Gi";
  };

  # The script in VolSync's image (restic, a shell), the keys from the
  # Secret.
  container =
    {
      entry,
      role,
      settle ? 0,
      deleteWait ? 0,
    }:
    {
      name = "nixlab-handover";
      image = images.volsync;
      command = [
        "/bin/sh"
        "-c"
        (h.script {
          inherit role settle deleteWait;
          inherit (entry)
            base
            marker
            oldRepo
            keepOldData
            ;
          app = entry.name;
          side = "kubernetes";
          paths = map (p: {
            dir = kubeDirOf p;
            inherit (p) repo convert;
            owner = kubeOwnerOf entry p;
            exclude = excludeOf entry p;
          }) entry.paths;
        })
      ];
      envFrom = [ { secretRef.name = secretName; } ];
      env = [
        {
          name = "RESTIC_CACHE_DIR";
          value = "/tmp/restic-cache";
        }
      ];
      securityContext = asRoot;
      inherit resources;
      volumeMounts = mountsOf entry;
    };
  # Its conversion's step, in the conversion's image (convertScript).
  convertContainer =
    {
      entry,
      role,
      settle ? 0,
    }:
    {
      name = "nixlab-convert";
      inherit (entry.convert) image;
      command = [
        "/bin/sh"
        "-c"
        (h.convertScript {
          inherit role settle;
          inherit (entry) convert;
          dirs = map (p: {
            dir = kubeDirOf p;
            owner = kubeOwnerOf entry p;
          }) (lib.filter (p: p.convert) entry.paths);
        })
      ];
      securityContext = asRoot;
      inherit resources;
      volumeMounts = mountsOf entry;
    };

  # Its claims, nixlab's (labelled so: the render check tells them from a
  # chart's own), in the takeover's wave. Kept (protect-stateful), as every
  # volume is when its app goes.
  claimObjects =
    entry:
    map (p: {
      apiVersion = "v1";
      kind = "PersistentVolumeClaim";
      metadata = {
        name = p.claim;
        inherit (entry) namespace;
        labels = {
          "app.kubernetes.io/name" = entry.name;
          "nixlab.dev/volume" = p.volume;
        };
        annotations."argocd.argoproj.io/sync-wave" = wave;
      };
      spec = {
        accessModes = [ "ReadWriteOnce" ];
        storageClassName = vars.storageClass;
        resources.requests.storage = p.size;
      };
    }) entry.paths;

  # On Kubernetes: the takeover, a Job before the app's workload, with the
  # app's claims (it's their first user: with a WaitForFirstConsumer class
  # they bind for it). It never gives up: a failing run (S3 down, a
  # conflict: exit 3) is restarted in place (CrashLoopBackOff, as an init
  # container's: NixlabHandoverConflict), and one waiting for the data
  # waits on (NixlabHandoverWaiting). Kept once done (no TTL): the GitOps
  # controller sees it complete, the app's workload goes ahead, and it
  # isn't run again while the app has its volumes. On the node of the
  # app's pods when they run (a ReadWriteOnce volume is attached to one
  # node), or the app's own (kubeNode). Named after its spec.
  restoreObjects =
    entry:
    let
      labels = {
        "nixlab.dev/app" = entry.name;
        "nixlab.dev/handover" = "take-over";
      };
      spec = {
        backoffLimit = 100000;
        template = {
          metadata.labels = labels;
          spec = {
            restartPolicy = "OnFailure";
            automountServiceAccountToken = false;
            securityContext.seccompProfile.type = "RuntimeDefault";
            affinity.podAffinity.preferredDuringSchedulingIgnoredDuringExecution = [
              {
                weight = 100;
                podAffinityTerm = {
                  labelSelector.matchLabels."app.kubernetes.io/name" = entry.name;
                  topologyKey = "kubernetes.io/hostname";
                };
              }
            ];
            initContainers = [
              (container {
                inherit entry;
                role = "takeover";
              })
            ];
            containers =
              if lib.any (p: p.convert) entry.paths then
                [
                  (convertContainer {
                    inherit entry;
                    role = "load";
                  })
                ]
              else
                [
                  {
                    name = "done";
                    image = images.volsync;
                    command = [
                      "/bin/sh"
                      "-c"
                      "true"
                    ];
                    securityContext.allowPrivilegeEscalation = false;
                    resources.requests = {
                      cpu = "1m";
                      memory = "8Mi";
                    };
                  }
                ];
            volumes = podVolumesOf entry;
          }
          // lib.optionalAttrs (entry.kubeNode != null) {
            nodeSelector."kubernetes.io/hostname" = entry.kubeNode;
          };
        };
      };
    in
    claimObjects entry
    ++ [
      {
        apiVersion = "batch/v1";
        kind = "Job";
        metadata = {
          name = hashed "${entry.name}-restore" spec;
          inherit (entry) namespace;
          inherit labels;
          annotations."argocd.argoproj.io/sync-wave" = wave;
        };
        inherit spec;
      }
    ];

  # Natively, the Kubernetes side's retire step: the app's volumes, kept
  # (protect-stateful keeps them anyway; a new app gets empty ones, which
  # the Job leaves alone), and a Job with them, after the app's own
  # objects (sync wave 1), waiting two minutes first for the app's last pod
  # to stop (and, with a conversion, its dump first). Named after its spec.
  retireObjects =
    entry:
    let
      labels = {
        "app.kubernetes.io/name" = entry.name;
        "nixlab.dev/handover" = "retire";
      };
      converted = lib.any (p: p.convert) entry.paths;
      spec = {
        # A failed run is tried again (Kubernetes' backoff: 10 seconds,
        # doubling, up to 6 minutes), 6 times; and none runs past 6 hours
        # (its settle, its snapshots, with keepOldData = false its 2 hours
        # waiting for the takeover, with room for slow uploads). Then the
        # Job fails: NixlabHandoverStuck.
        backoffLimit = 6;
        activeDeadlineSeconds = 6 * 3600;
        # A day after it finished, Kubernetes deletes it, and the GitOps
        # controller (self-heal; Flux's interval) creates it again: it runs
        # once a day. That's safe (it hands over only data that's here and
        # not handed over yet, so a done one does nothing), and it's the
        # retry after a failed one (kept a day for its logs and the alert)
        # and, with keepOldData = false, the later run that deletes the data
        # once taken.
        ttlSecondsAfterFinished = 86400;
        template = {
          metadata.labels = labels;
          spec = {
            restartPolicy = "Never";
            automountServiceAccountToken = false;
            securityContext.seccompProfile.type = "RuntimeDefault";
            containers = [
              (container {
                inherit entry;
                role = "retire";
                settle = if converted then 0 else 120;
                deleteWait = 7200;
              })
            ];
            volumes = podVolumesOf entry;
          }
          // lib.optionalAttrs converted {
            initContainers = [
              (convertContainer {
                inherit entry;
                role = "dump";
                settle = 120;
              })
            ];
          };
        };
      };
    in
    map (o: o // { metadata = removeAttrs o.metadata [ "annotations" ]; }) (claimObjects entry)
    ++ [
      {
        apiVersion = "batch/v1";
        kind = "Job";
        metadata = {
          name = hashed "${entry.name}-handover" spec;
          inherit (entry) namespace;
          inherit labels;
          annotations."argocd.argoproj.io/sync-wave" = "1";
        };
        inherit spec;
      }
    ];
}
