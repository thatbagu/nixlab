# nixidyEnv and userVars are special arguments from mkNixlab
# (lib/build/mk-nixlab.nix).
{
  config,
  lib,
  pkgs,
  nixidyEnv,
  userVars,
  derived,
  secretsFile,
  # The shared library (lib/).
  nixlab,
  ...
}@args:

# Workloads are deployed by Argo CD from the rendered branch (see
# modules/k8s/nixidy.nix), their Secrets included (decrypted in the cluster,
# see modules/k8s/platform/core/secrets.nix). The host places the age key in
# the cluster and, on a fresh cluster, installs Argo CD once. With
# gitops.enable = false there's no Argo CD: k3s applies the rendered
# manifests itself.
with lib;
let
  cfg = config.modules.k8s;
  gitops = import ../../../k8s/backends/gitops { inherit lib; };
  engine = gitops.selected derived;
  inherit (nixlab) leftovers network;
  # The Kubernetes Secrets (platform/core/secrets.nix), encrypted.
  hasSecrets = lib.any (s: !s.nodeOnly) nixidyEnv.config.nixlab.secrets.declared;
  secretFiles = nixidyEnv.config.nixlab.secrets.files;
  # The cluster's own age key (secrets.yaml: cluster_age_key), for
  # secrets/k8s/ only: what the cluster gets (Argo CD's or Flux's sops-age)
  # and what the master decrypts them with. Never the nodes' key, which also
  # opens secrets.yaml (the disk passphrase, the k3s token, every WireGuard
  # private key, ...). Labs from before it (no cluster_age_key) keep the
  # nodes' key, with a warning. Its name is plaintext in the encrypted file:
  # `nixlab secrets split-key` adds it, `nixlab init` too.
  hasClusterKey =
    builtins.pathExists secretsFile
    && any (hasPrefix "cluster_age_key:") (splitString "\n" (builtins.readFile secretsFile));
  sopsKeyFile =
    if hasClusterKey then config.sops.secrets.cluster_age_key.path else config.sops.age.keyFile;

  # Without Argo CD: one manifest per app for k3s' auto-deploy directory, in
  # the order Argo CD would apply it (namespace, CRDs, the rest). k3s applies
  # them, re-applies on change and retries until what they need exists.
  # An app with a takeover (its data restored before its workload exists:
  # <app>-handover, modules/k8s/handover.nix) isn't among them: its manifest
  # is written by nixlab-handover-gate-<app> once that's done (gated), and
  # neither is its takeover's: the gate applies it itself, so a takeover
  # deleted while the app ran natively is made again (k3s doesn't apply a
  # manifest again whose content it has applied before).
  renderedApps = removeAttrs nixidyEnv.config.applications [
    "apps"
    "__bootstrap"
  ];
  deployed = attrNames renderedApps;
  # The first app, by name, of those in namespace `ns` (it writes the
  # namespace when no app declares it as an object): a gated app's takeover
  # (applied first, by the gate below, before the app's own manifest exists)
  # before any other app of its namespace, so the namespace is there when
  # the gate applies it.
  ownerOf =
    ns:
    let
      inNs = filter (n: renderedApps.${n}.namespace == ns) deployed;
      takeovers = filter (n: hasSuffix "-handover" n) inNs;
    in
    head (sort lessThan (if takeovers != [ ] then takeovers else inNs));
  gated = filterAttrs (n: _: renderedApps ? "${n}-handover") renderedApps;
  # Every Namespace a deployed app declares as an object (nixlab-secrets',
  # with VolSync's privileged-movers annotation, say): evaluated straight
  # from the render's own objects (nixidy.nix's declaredNamespaces does the
  # same), not read back off the rendered files - `ls` over several apps'
  # directories isn't a reliable way to ask this inside the Nix sandbox.
  declaredNamespaces = unique (
    concatMap (app: map (o: o.metadata.name) (filter (o: o.kind == "Namespace") app.objects)) (
      attrValues renderedApps
    )
  );
  manifestOf =
    name: app:
    pkgs.runCommand "nixlab-${name}.yaml" { } ''
      dir=${nixidyEnv.environmentPackage}/${name}
      {
        # The namespace, unless an app of the render declares it as an
        # object (nixlab-secrets', with VolSync's privileged-movers
        # annotation, say): then that app's manifest is its one owner.
        # Two manifests with one Namespace would overwrite each other,
        # the last applied winning, and a bare one drops the annotation.
        # A namespace several apps share (metallb and metallb-config) is
        # written by the first of them only, by name.
        ${optionalString (ownerOf app.namespace == name && !elem app.namespace declaredNamespaces) ''
          printf 'apiVersion: v1\nkind: Namespace\nmetadata:\n  name: %s\n' ${escapeShellArg app.namespace}
          # nixlab's (leftovers.nix), unless it's one of Kubernetes' own.
          ${optionalString (!elem app.namespace leftovers.systemNamespaces) (
            "echo '  labels:'\n"
            + concatStrings (mapAttrsToList (k: v: "echo '    ${k}: ${v}'\n") leftovers.namespaceLabels)
          )}
        ''}
        for f in "$dir"/CustomResourceDefinition-*.yaml; do [ -e "$f" ] && { echo ---; cat "$f"; }; done
        for f in "$dir"/*.yaml; do
          [ -e "$f" ] || continue
          case "$f" in */CustomResourceDefinition-*) continue ;; esac
          # Charts' test hooks (helm test): Argo CD skips them, so does this.
          grep -q 'helm.sh/hook: test' "$f" && continue
          echo ---; cat "$f"
        done
      } > $out
      ${optionalString cfg.stripImageDigests "sed -i -E 's/@sha256:[0-9a-f]{64}//' $out"}
    '';
  # (nixidy's own entries, the app-of-apps and its bootstrap, aren't apps.)
  appManifests = mapAttrs' (
    name: app: nameValuePair "nixlab-${name}" { source = manifestOf name app; }
  ) (removeAttrs renderedApps (attrNames gated ++ map (n: "${n}-handover") (attrNames gated)));
  manifestDir = "/var/lib/rancher/k3s/server/manifests";
  # A gated app's takeover Job (its <app>-handover app's).
  restoreJobOf =
    name:
    let
      h = renderedApps."${name}-handover";
      job = findFirst (o: o.kind == "Job") null h.objects;
    in
    {
      inherit (h) namespace;
      inherit (job.metadata) name;
    };
  # The node's tools (nixlab <command>, or nixlab-<command>).
  appBackupTools = import ../app-backups-tools.nix { inherit pkgs; };
  nodeCommands =
    optionals derived.backups.apps.enable [
      {
        name = "backup-now";
        package = appBackupTools.backupNow;
        usage = "nixlab backup-now <namespace>/<claim>";
        about = "Back one volume up now (per-app backups)";
      }
      {
        name = "restore";
        package = appBackupTools.restore;
        usage = "nixlab restore <namespace>/<claim> [--as-of <time> | --storage-class <class>] [--yes]";
        about = "Restore one volume from its backups";
        details = "Replaces its contents (newer files go); stops its apps meanwhile, pausing Argo CD or Flux, and starts them again; --as-of: the last backup before that time; --storage-class: moves it to that class (backed up now, recreated there, restored), for a volume whose class the render changed.";
      }
      {
        name = "restore-all";
        package = appBackupTools.restoreAll;
        usage = "nixlab restore-all --as-of <time> [--yes]";
        about = "Restore every volume as it was at one moment";
        details = "After a new cluster: its first backups are of empty volumes, so a time is needed.";
      }
      {
        name = "restore-db";
        package = appBackupTools.restoreDb;
        usage = "nixlab restore-db <namespace>/<name> [<dump file>] [--yes]";
        about = "Restore a nixlab.database from a dump";
        details = "The newest dump by default; stops the apps reading its Secret meanwhile. Restore its <name>-dumps volume first for an older one.";
      }
    ]
    ++ optional derived.layers.longhorn {
      name = "longhorn-reset-node";
      package = import ../longhorn-tools.nix { inherit pkgs; };
      usage = "nixlab longhorn-reset-node <node> [--yes]";
      about = "Forget a reinstalled node's old Longhorn disk";
      details = "Its degraded volumes then rebuild onto the new disk; nixlab reinstall runs it.";
    }
    ++ optional (config.nixlab.backupTools ? restoreEtcd) {
      name = "restore-etcd";
      package = config.nixlab.backupTools.restoreEtcd;
      usage = "nixlab restore-etcd [<snapshot>] [--yes]";
      about = "Restore the control plane from an off-site etcd snapshot";
      details = "The newest by default; replaces every Kubernetes object (not the volumes' data). k3s stops meanwhile (docs/backups.md).";
    }
    ++ optional (derived.layers.longhorn && derived.backups.enable) {
      name = "longhorn-prune-backups";
      package = import ../longhorn-prune.nix { inherit pkgs; };
      usage = "nixlab longhorn-prune-backups [--older-than <days>] [--yes]";
      about = "Delete backups of volumes that no longer exist";
      details = "Lists them and asks first; keeps ones newer than 7 days (--older-than).";
    };

  # Everything the parts (./packages.nix, ./maintenance.nix, ./secrets.nix,
  # ./manifests.nix, ./network.nix, ./gateway-handover.nix, ./gitops.nix)
  # need beyond their own module arguments: this file's own `let` bindings,
  # plus the standard arguments, unchanged, so a part is a plain function of
  # (args // shared).
  shared = {
    inherit
      cfg
      gitops
      engine
      leftovers
      network
      hasSecrets
      secretFiles
      hasClusterKey
      sopsKeyFile
      renderedApps
      deployed
      ownerOf
      gated
      declaredNamespaces
      manifestOf
      appManifests
      manifestDir
      restoreJobOf
      appBackupTools
      nodeCommands
      ;
  };
  partArgs = args // shared;
in
{
  options.modules.k8s = {
    enable = mkEnableOption "the master's part of the cluster setup (age key, Argo CD bootstrap)";
    stripImageDigests = mkOption {
      type = types.bool;
      default = false;
      internal = true;
      description = ''
        Only for offline VM tests: drop the registry digests from the
        manifests the master applies itself (k3s' auto-deploy directory, the
        pod network's and the GitOps controller's bootstraps), so images
        preloaded into k3s (which keep only their tag) match. Real nodes keep
        the digests.
      '';
    };
    bootstrap = mkOption {
      type = types.bool;
      default = true;
      description = ''
        Install the GitOps engine (gitops.engine: Argo CD and its parent "apps"
        Application, or Flux and its Kustomizations) on a fresh cluster. Runs
        once: as soon as the root "apps" object exists, the engine manages
        everything (itself included) and this does nothing.
      '';
    };
  };

  config = mkIf cfg.enable (mkMerge [
    (import ./packages.nix partArgs)
    (import ./maintenance.nix partArgs)
    (import ./secrets.nix partArgs)
    (import ./manifests.nix partArgs)
    (import ./network.nix partArgs)
    (import ./gateway-handover.nix partArgs)
    (import ./gitops.nix partArgs)
  ]);
}
