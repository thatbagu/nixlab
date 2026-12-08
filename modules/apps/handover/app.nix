# The declarative runtime switch on the platform's side (modules/apps/handover
# has the names and the scripts): which apps get it, and its Kubernetes
# objects: the takeover as an init container in the app's pod, and the
# retire step as a Job next to the app's kept volumes once it runs natively.
# (The node's side: modules/nixos/native/apps.)
{ lib, vars }:

let
  h = import ./default.nix { inherit lib; };
  inherit (import ../../../lib/images.nix { inherit lib; }) images;
  inherit (import ../../../lib/names.nix { inherit lib; }) dnsLabel;
  repo = vars.backups.appsRepository;
in
rec {
  # The data goes through per-app backups' S3 bucket: without it, there's
  # no way across.
  transport = vars.backups.apps.enable && repo != null;
  # The bucket's keys and restic's password, in each app's namespace
  # (platform/core/secrets.nix).
  secretName = "nixlab-handover";
  # Where the volumes are mounted in its containers.
  mountRoot = "/nixlab-handover";

  # An app's handover (nixlab.handovers), or null when it has none: no
  # Kubernetes, no transport, no state, `fresh`, or no node known for its
  # native side (`node`, or the NAS).
  #   state     { "<native path>" = "<size>"; }
  #   stateMap  { "<native path>" = "<path on Kubernetes>"; } (else the same)
  #   owner     natively, a container's uid (its data is its)
  #   kubeOwner on Kubernetes, who a restored path is given to (the
  #             script's `owner`)
  entryOf =
    {
      name,
      namespace ? name,
      runtime,
      node ? null,
      stateOn ? "node",
      state,
      stateMap ? { },
      noBackup ? [ ],
      keepOldData ? true,
      fresh ? false,
      nixos ? null,
      image ? null,
      owner ? null,
      kubeOwner ? "",
    }:
    let
      on = vars.kube && transport && !fresh && state != { } && (node != null || stateOn == "nas");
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
          noBackup
          ;
        inherit (repo) base;
        marker = h.markerOf { inherit namespace name; };
        oldRepo = h.oldRepoOf { inherit namespace name; };
        paths = lib.mapAttrsToList (
          native: size:
          let
            kubernetes = stateMap.${native} or native;
          in
          {
            inherit native kubernetes size;
            claim = h.claimOf name kubernetes;
            repo = h.repoOf {
              inherit namespace name;
              path = kubernetes;
            };
          }
        ) state;
      };

  # The script in VolSync's image (restic, a shell), with the volumes at
  # /nixlab-handover/<claim>, the keys from the Secret.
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
          owner = entry.kubeOwner;
          paths = map (p: {
            dir = "${mountRoot}/${p.claim}";
            inherit (p) repo;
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
      # As root: restored files keep their owners, and a path may be given
      # to the app's user.
      securityContext = {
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
      volumeMounts = map (p: {
        name = p.claim;
        mountPath = "${mountRoot}/${p.claim}";
      }) entry.paths;
    };

  # On Kubernetes (webApp arguments): the takeover first, before the app
  # starts, and a label saying so (nixlab status, the alerts).
  podArgs =
    entry:
    lib.optionalAttrs (entry != null && entry.runtime == "kubernetes") {
      initContainers = [
        (container {
          inherit entry;
          role = "takeover";
        })
      ];
      labels."nixlab.dev/handover" = "take-over";
    };

  # Natively, the Kubernetes side's retire step: the app's volumes, kept
  # (protect-stateful keeps them anyway; a new app gets empty ones, which
  # the Job leaves alone), and a Job with them, after the app's own
  # objects (sync wave 1), waiting two minutes first for the app's last pod
  # to stop. Named after its spec: a changed one is a new Job.
  retireObjects =
    entry:
    let
      labels = {
        "app.kubernetes.io/name" = entry.name;
        "nixlab.dev/handover" = "retire";
      };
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
                settle = 120;
                deleteWait = 7200;
              })
            ];
            volumes = map (p: {
              name = p.claim;
              persistentVolumeClaim.claimName = p.claim;
            }) entry.paths;
          };
        };
      };
    in
    map (p: {
      apiVersion = "v1";
      kind = "PersistentVolumeClaim";
      metadata = {
        name = p.claim;
        inherit (entry) namespace;
        labels."app.kubernetes.io/name" = entry.name;
      };
      spec = {
        accessModes = [ "ReadWriteOnce" ];
        storageClassName = vars.storageClass;
        resources.requests.storage = p.size;
      };
    }) entry.paths
    ++ [
      {
        apiVersion = "batch/v1";
        kind = "Job";
        metadata = {
          name = dnsLabel "${entry.name}-handover-${
            builtins.substring 0 8 (builtins.hashString "sha256" (builtins.toJSON spec))
          }";
          inherit (entry) namespace;
          inherit labels;
          annotations."argocd.argoproj.io/sync-wave" = "1";
        };
        inherit spec;
      }
    ];
}
