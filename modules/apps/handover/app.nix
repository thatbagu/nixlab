# The declarative runtime switch on the platform's side (modules/apps/handover
# has the names and the scripts): which apps get it, and its Kubernetes
# objects, the same for an app from an image, a NixOS image or a Helm chart:
# the app's claims and, while it runs on Kubernetes, the takeover as a Job
# that runs before the app's workload exists (a sync wave of its own: Argo
# CD's within the app, Flux's dependsOn; without GitOps the master holds the
# app's manifest back: modules/nixos/cluster/bootstrap/manifests.nix); once it runs
# natively, the retire step as a Job next to its kept claims. Nothing in the
# app's own pods. (The node's side: modules/nixos/native/apps.)
{
  lib,
  vars,
  images,
  names,
}:

let
  h = import ./default.nix { inherit lib names; };
  inherit (names) dnsLabel;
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
  inherit (h)
    volumesOf
    claimOf
    repoOf
    handoverErrors
    kubeForms
    pairsOf
    pairOf
    moveFor
    forms
    onKube
    ;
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
  #   convert    h.convertOf's, or null (toKubernetes/toNative: a
  #              direction's own dump, load, exclude: h.convertFor)
  #   hooks      the override's hooks ({ retire.before; ...; packages;
  #              image; envFrom; }), or null: h.hooksOn says each side's
  #   retireClaims  [ { claim; var; sub ? ""; } ]: on Kubernetes, claims
  #              besides its volumes its retire Job's hooks mount (at
  #              /nixlab-handover/<claim>, its directory <sub> as $<var>):
  #              what the app's own objects leave there, at rest, for
  #              them (a chart's own database: modules/apps/catalog.nix)
  #   owner      natively, a container's uid (its data is its)
  #   kubeOwner  on Kubernetes, who restored data is given to unless a
  #              volume says (the script's `owner`)
  #   kubeNode   on Kubernetes, the node it's pinned to
  #   kubeForm   its form on Kubernetes: "image", "chart", "nixos-image"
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
      hooks ? null,
      retireClaims ? [ ],
      # Its form on Kubernetes ("image", "chart", "nixos-image"): the
      # switches it makes, native-><it> and back.
      kubeForm ? h.forms.image,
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
      # An entry without Kubernetes at all still needs one: moving a native
      # app to another node (modules/nixos/native/apps/handover.nix) is the
      # same retire/takeover, between two native places instead of native
      # and Kubernetes.
      on = transport && !fresh && handed != [ ] && (node != null || stateOn == "nas");
      errors = h.handoverErrors {
        who = name;
        handover = lib.filterAttrs (_: v: v != null) { inherit convert hooks; };
      };
      # Its switches (native-><its form> and back).
      pairs = h.pairsOf [ kubeForm ];
      # A conversion with nothing to do on its switches (only another
      # form's: convert."native->chart" for an app as its NixOS image) is
      # none here.
      convert' =
        if
          convert != null
          && lib.all (
            p:
            let
              c = h.convertFor convert p;
            in
            c.dump == "" && c.load == "" && c.exclude == [ ]
          ) pairs
        then
          null
        else
          convert;
      oneSided = h.oneSidedErrors {
        who = name;
        inherit volumes;
        convert = convert';
        inherit hooks;
      };
    in
    assert lib.assertMsg (errors == [ ]) (lib.concatStringsSep "\n" errors);
    assert lib.assertMsg (!on || oneSided == [ ]) (lib.concatStringsSep "\n" oneSided);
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
          hooks
          retireClaims
          kubeForm
          ;
        convert = convert';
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
            convert = convert' != null && lib.elem v.name convert'.volumes;
          }
        ) handed;
      };

  # A volume's data directory in the Jobs' pods, and who restored data is
  # given to there.
  kubeDirOf = p: h.under "${mountRoot}/${p.claim}" p.subPath.kubernetes;
  kubeOwnerOf = entry: p: if p.owner.kubernetes != null then p.owner.kubernetes else entry.kubeOwner;
  # What a volume's snapshot leaves out: its own exclusions, and what its
  # conversion's dump replaces (here: the way to the node).
  excludeOf =
    entry: p:
    p.exclude
    ++
      lib.optionals p.convert
        (h.convertFor entry.convert (h.pairOn "kubernetes" true entry.kubeForm)).exclude;
  # Its hooks here, on Kubernetes.
  kubeHooksOf = entry: h.hooksOn "kubernetes" entry.hooks;
  # Its volumes on Kubernetes: those it has there (not native only).
  kubeVolumesOf = entry: lib.filter h.onKube entry.paths;
  kubePathsOf =
    entry:
    map (p: {
      dir = kubeDirOf p;
      inherit (p) repo convert volume;
      owner = kubeOwnerOf entry p;
      exclude = excludeOf entry p;
    }) (kubeVolumesOf entry);

  # The volumes, at /nixlab-handover/<claim>.
  mountsOf =
    entry:
    map (p: {
      name = p.claim;
      mountPath = "${mountRoot}/${p.claim}";
    }) (kubeVolumesOf entry);
  podVolumesOf =
    entry:
    map (p: {
      name = p.claim;
      persistentVolumeClaim.claimName = p.claim;
    }) (kubeVolumesOf entry);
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
        (h.script (
          {
            inherit role settle deleteWait;
            inherit (entry)
              base
              marker
              oldRepo
              keepOldData
              ;
            app = entry.name;
            side = "kubernetes";
            paths = kubePathsOf entry;
            inherit (entry) kubeForm;
            # Marked pending here, run by their own containers (hookContainer).
            hooks = kubeHooksOf entry;
            runHooks = false;
          }
          # A retire always hands over to native (Kubernetes never retires
          # to itself): its own place (h.placeOf), since more than one can
          # be "native" now (moving a native app between nodes).
          // lib.optionalAttrs (role == "retire") { handTo = h.placeOf entry; }
        ))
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
          # Dumped here on the way to the node, loaded here on the way from
          # it.
          convert = h.convertFor entry.convert (h.pairOn "kubernetes" (role == "dump") entry.kubeForm);
          dirs = map (p: {
            dir = kubeDirOf p;
            owner = kubeOwnerOf entry p;
          }) (lib.filter (p: p.convert) (kubeVolumesOf entry));
        })
      ];
      securityContext = asRoot;
      inherit resources;
      volumeMounts = mountsOf entry;
    };

  # One of its hooks (hooks.<step>.<when>: point, as retire_before), in a
  # container of its own: hooks.image (else VolSync's), as root, with the
  # volumes and the handover's Secret (and hooks.envFrom's). It runs when
  # its step has something to hand over (retire.before), or when the
  # script left it pending.
  hookContainer =
    {
      entry,
      point,
      settle ? 0,
      # [ { claim; var; sub ? ""; } ]: more claims, mounted (retireClaims).
      claims ? [ ],
    }:
    {
      name = "nixlab-hook-${lib.replaceStrings [ "_" ] [ "-" ] point}";
      image = entry.hooks.image or images.volsync;
      command = [
        "/bin/sh"
        "-c"
        (h.script {
          role = "hook";
          hookPoint = point;
          inherit settle;
          inherit (entry)
            base
            marker
            oldRepo
            keepOldData
            ;
          app = entry.name;
          side = "kubernetes";
          paths = kubePathsOf entry;
          hooks = kubeHooksOf entry;
          inherit (entry) kubeForm;
        })
      ];
      envFrom = [ { secretRef.name = secretName; } ] ++ (entry.hooks.envFrom or [ ]);
      securityContext = asRoot;
      inherit resources;
      volumeMounts =
        mountsOf entry
        ++ map (c: {
          name = c.claim;
          mountPath = "${mountRoot}/${c.claim}";
        }) claims;
    }
    // lib.optionalAttrs (claims != [ ]) {
      env = map (c: {
        name = c.var;
        value = h.under "${mountRoot}/${c.claim}" (c.sub or "");
      }) claims;
    };
  hasHook = entry: point: kubeHooksOf entry ? ${point};
  # A Job's pod's steps in order: all but the last as init containers.
  stepsOf =
    steps:
    lib.optionalAttrs (lib.length steps > 1) { initContainers = lib.init steps; }
    // {
      containers = [ (lib.last steps) ];
    };
  done = {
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
    }) (kubeVolumesOf entry);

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
      converted = lib.any (p: p.convert) (kubeVolumesOf entry);
      before = hasHook entry "takeover_before";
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
            volumes = podVolumesOf entry;
          }
          # The takeover, a conversion's load, the takeover.before hook (an
          # init container, as the takeover: NixlabHandoverConflict), and
          # `done` when there's no load to end with.
          // stepsOf (
            [
              (container {
                inherit entry;
                role = "takeover";
              })
            ]
            ++ lib.optional converted (convertContainer {
              inherit entry;
              role = "load";
            })
            ++ lib.optional before (hookContainer {
              inherit entry;
              point = "takeover_before";
            })
            ++ lib.optional (before || !converted) done
          )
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

  # On Kubernetes, the takeover.after hook (none: nothing): a Job after the
  # app's workload (Argo CD's sync wave 1, within the app: once it's
  # healthy; without Argo CD, next to it), near its pods (or on its node),
  # running the hook once the takeover left it pending. Like the retire
  # Job, tried 6 times, and deleted a day after it finished to be made
  # again (doing nothing then, unless the hook is still pending): a failed
  # one is NixlabHandoverStuck. Named after its spec.
  afterObjects =
    entry:
    let
      labels = {
        "nixlab.dev/app" = entry.name;
        "nixlab.dev/handover" = "after";
      };
      spec = {
        backoffLimit = 6;
        activeDeadlineSeconds = 6 * 3600;
        ttlSecondsAfterFinished = 86400;
        template = {
          metadata.labels = labels;
          spec = {
            restartPolicy = "Never";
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
            containers = [
              (hookContainer {
                inherit entry;
                point = "takeover_after";
              })
            ];
            volumes = podVolumesOf entry;
          }
          // lib.optionalAttrs (entry.kubeNode != null) {
            nodeSelector."kubernetes.io/hostname" = entry.kubeNode;
          };
        };
      };
    in
    lib.optionals (hasHook entry "takeover_after") [
      {
        apiVersion = "batch/v1";
        kind = "Job";
        metadata = {
          # (-handover-<hash>: NixlabHandoverStuck's.)
          name = hashed "${entry.name}-after-handover" spec;
          inherit (entry) namespace;
          inherit labels;
          annotations."argocd.argoproj.io/sync-wave" = "1";
        };
        inherit spec;
      }
    ];

  # On Kubernetes, the retire.running hook (none: nothing): a Job in a
  # sync wave before the rest of this Application (wave, the same one the
  # takeover's claims use: ahead of everything), so Argo CD waits for it to
  # be healthy before the next wave prunes the app's own workload (nixlab
  # already relies on this ordering for the retire step's own wave "1":
  # modules/k8s/handover.nix's pruneLast = false, the comment on
  # `retireObjects` below). That's also why it mounts nothing: the app's
  # pod still has the claims (it hasn't been pruned yet), so this hook
  # can't read or write them; reach the app over its own Service if it
  # needs to touch its data (e.g. its own maintenance-mode endpoint). Kept
  # once done (no TTL, like the takeover's): it never runs again, so a
  # hook that can't tell "pending" from "already handed over" (it has no
  # volume to mark) still runs exactly once.
  runningObjects =
    entry:
    let
      noVolumes = entry // {
        paths = [ ];
      };
      labels = {
        "nixlab.dev/app" = entry.name;
        "nixlab.dev/handover" = "running";
      };
      spec = {
        backoffLimit = 6;
        activeDeadlineSeconds = 6 * 3600;
        template = {
          metadata.labels = labels;
          spec = {
            restartPolicy = "Never";
            automountServiceAccountToken = false;
            securityContext.seccompProfile.type = "RuntimeDefault";
            containers = [
              (hookContainer {
                entry = noVolumes;
                point = "retire_running";
              })
            ];
          }
          // lib.optionalAttrs (entry.kubeNode != null) {
            nodeSelector."kubernetes.io/hostname" = entry.kubeNode;
          };
        };
      };
    in
    lib.optionals (hasHook entry "retire_running") [
      {
        apiVersion = "batch/v1";
        kind = "Job";
        metadata = {
          # (-handover-<hash>: NixlabHandoverStuck's.)
          name = hashed "${entry.name}-running-handover" spec;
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
      converted = lib.any (p: p.convert) (kubeVolumesOf entry);
      after = hasHook entry "retire_after";
      # The retire.before hook, a conversion's dump, the retire step, the
      # retire.after hook: the first waits two minutes for the app's last
      # pod to stop.
      steps = lib.imap0 (i: step: step (if i == 0 then 120 else 0)) (
        lib.optional (hasHook entry "retire_before") (
          settle:
          hookContainer {
            inherit entry settle;
            point = "retire_before";
            claims = entry.retireClaims or [ ];
          }
        )
        ++ lib.optional converted (
          settle:
          convertContainer {
            inherit entry settle;
            role = "dump";
          }
        )
        ++ [
          (
            settle:
            container {
              inherit entry settle;
              role = "retire";
              # With retire.after, deleting the old data (keepOldData =
              # false) waits for a later run: the hook runs after this
              # step, on the data.
              deleteWait = if after then 0 else 7200;
            }
          )
        ]
        ++ lib.optional after (
          settle:
          hookContainer {
            inherit entry settle;
            point = "retire_after";
            claims = entry.retireClaims or [ ];
          }
        )
      );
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
            volumes =
              podVolumesOf entry
              ++ lib.optionals (hasHook entry "retire_before" || after) (
                map (c: {
                  name = c.claim;
                  persistentVolumeClaim.claimName = c.claim;
                }) (entry.retireClaims or [ ])
              );
          }
          // stepsOf steps;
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
    ]
    ++ runningObjects entry;
}
