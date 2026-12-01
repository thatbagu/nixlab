# Kubernetes Secrets: through git, still encrypted (platform/core/secrets.nix),
# your own (mkFlake's extraSecrets) and the namespaces they go in.
{
  baseVars,
  expect,
  foreignLab,
  foreignLabArgs,
  is,
  labs,
  lib,
  master,
  mkFlake,
  mkNixlab,
  mkTestLab,
  pkgs,
  secretsScript,
  secretsScriptOf,
  testLabArgs,
  testSecrets,
}:

{
  # Secrets through git, still encrypted, decrypted in the cluster
  # (platform/core/secrets.nix).
  gitops-secrets =
    let
      env = labs.default.nixidyEnv;
      files = env.config.nixidy.extraFiles;
      fluxFiles = labs.flux.nixidyEnv.config.nixidy.extraFiles;
      fluxApp = builtins.fromJSON fluxFiles."flux-apps/Kustomization-nixlab-secrets.yaml".text;
      ksops = builtins.fromJSON files."nixlab-secrets/ksops.yaml".text;
    in
    expect "gitops-secrets" [
      (is (lib.all (f: files ? "nixlab-secrets/secrets/${f}") [
        "pihole-system/pihole-admin.yaml"
        "wireguard-system/wireguard-secrets.yaml"
      ]) "the encrypted files are copied into the render as they are")
      (is (
        lib.elem "./secrets/pihole-system/pihole-admin.yaml" ksops.files
        && files ? "nixlab-secrets/kustomization.yaml"
      ) "Argo CD: KSOPS decrypts them (a Kustomize generator)")
      (is (
        env.config.applications.apps.resources.applications.nixlab-secrets.spec.source.path
        == "./nixlab-secrets"
        &&
          env.config.applications.apps.resources.applications.nixlab-secrets.spec.source.plugin.name
          == "ksops"
      ) "Argo CD deploys the whole directory (objects and Secrets) through the KSOPS plugin")
      (is (
        let
          repo = env.config.applications.argocd.helm.releases.argocd.values.repoServer;
        in
        lib.any (
          c: c.name == "ksops" && c.command == [ "/var/run/argocd/argocd-cmp-server" ]
        ) repo.extraContainers
      ) "Argo CD runs KSOPS as its sidecar plugin")
      (is (
        fluxApp.spec.decryption == {
          provider = "sops";
          secretRef.name = "sops-age";
        }
        && fluxApp.spec.path == "./nixlab-secrets"
      ) "Flux: its Kustomization decrypts them itself")
      (is (!(fluxFiles ? "nixlab-secrets/kustomization.yaml")) "Flux: no Kustomize setup needed")
      (is (
        (master labs.default).systemd.services ? nixlab-age-key
        && lib.hasInfix "argocd" (master labs.default).systemd.services.nixlab-age-key.script
      ) "Argo CD: the master puts the age key in Argo CD's namespace")
      (is (
        lib.hasInfix "flux-system" (master labs.flux).systemd.services.nixlab-age-key.script
        && lib.hasInfix "age.agekey" (master labs.flux).systemd.services.nixlab-age-key.script
      ) "Flux: in flux-system, as a *.agekey entry")
      (is (
        (master labs.no-gitops).systemd.services ? nixlab-k8s-secrets
        && !((master labs.no-gitops).systemd.services ? nixlab-age-key)
      ) "without GitOps: the master decrypts and applies them itself")
    ];

  # A changed Secret rolls the workloads that use it (their pod template's
  # hash), and only those.
  secrets-rollout =
    let
      # A secrets dir with one change from the test one.
      changed =
        f:
        pkgs.runCommand "secrets-k8s" {
          nativeBuildInputs = [ pkgs.yq-go ];
        } "cp -r ${../secrets/k8s} $out; chmod -R u+w $out; cd $out; ${f}";
      # Workloads' pods roll when a Secret they use changes: its file's hash
      # on the pod template.
      secretsHash =
        lab: app: kind: name:
        let
          o = lib.findFirst (
            o: o.kind == kind && o.metadata.name == name
          ) null lab.nixidyEnv.config.build._transformedObjects.${app};
        in
        o.spec.template.metadata.annotations."nixlab.dev/secrets-hash" or null;
      rekeyedLab = mkNixlab (
        testLabArgs { }
        // {
          secretsDir = changed "yq -i '.stringData.server-private-key = \"other\"' wireguard-system/wireguard-secrets.yaml";
        }
      );
    in
    expect "secrets-rollout" [
      (is (
        secretsHash labs.default "wireguard" "Deployment" "wireguard" != null
        &&
          secretsHash labs.default "wireguard" "Deployment" "wireguard"
          != secretsHash rekeyedLab "wireguard" "Deployment" "wireguard"
      ) "a changed Secret changes the pod-template hash of the workloads using it (they roll)")
      (is (
        secretsHash labs.default "pihole" "Deployment" "pihole" != null
        &&
          secretsHash labs.default "pihole" "Deployment" "pihole"
          == secretsHash rekeyedLab "pihole" "Deployment" "pihole"
      ) "and not of the others")
      (is (
        secretsHash labs.default "traefik" "Deployment" "traefik" == null
      ) "a workload using none of nixlab's Secrets has no hash")
    ];

  # Secrets that would leak or break the render are refused: plaintext, a
  # missing file, a missing key.
  secrets-refused =
    let
      withSecretsDir =
        dir:
        builtins.tryEval
          (mkNixlab {
            vars = baseVars;
            secretsFile = testSecrets;
            secretsDir = dir;
            hardwareConfig = _: ../../template/hosts/example/hardware-configuration.nix;
          }).nixidyEnv.environmentPackage.drvPath;
      # A secrets dir with one change from the test one.
      changed =
        f:
        pkgs.runCommand "secrets-k8s" {
          nativeBuildInputs = [ pkgs.yq-go ];
        } "cp -r ${../secrets/k8s} $out; chmod -R u+w $out; cd $out; ${f}";
    in
    expect "secrets-refused" [
      (is (
        !(withSecretsDir ../secrets/k8s).success
      ) "plaintext Secrets are refused (the render is published)")
      (is (
        !(withSecretsDir (changed "rm pihole-system/pihole-admin.yaml")).success
      ) "a missing Secret file is refused")
      (is (
        !(withSecretsDir (changed "yq -i 'del(.stringData.password)' pihole-system/pihole-admin.yaml"))
        .success
      ) "a Secret missing a key is refused")
    ];

  # The cluster's own age key (cluster_age_key): what decrypts the Secrets
  # with it, and without it (labs from before split-key).
  secrets-cluster-key =
    let
      # The cluster's own age key (secrets.yaml: cluster_age_key).
      withClusterKey =
        overrides:
        mkNixlab (
          testLabArgs { inherit overrides; }
          // {
            secretsFile = builtins.toFile "secrets.yaml" (
              builtins.readFile testSecrets + "cluster_age_key: test\n"
            );
          }
        );
      keyed = master (withClusterKey { });
      keyedFlux = master (withClusterKey {
        gitops.engine = "flux";
      });
      keyedNoGitops = master (withClusterKey {
        gitops.enable = false;
      });
      clusterKeyPath = keyed.sops.secrets.cluster_age_key.path;
      warnsOfNodesKey = m: lib.any (lib.hasInfix "split-key") m.warnings;
    in
    expect "secrets-cluster-key" [
      (is (
        lib.hasInfix "=${clusterKeyPath} " keyed.systemd.services.nixlab-age-key.script
        && !(lib.hasInfix keyed.sops.age.keyFile keyed.systemd.services.nixlab-age-key.script)
        && lib.hasInfix "=${keyedFlux.sops.secrets.cluster_age_key.path} " keyedFlux.systemd.services.nixlab-age-key.script
      ) "with cluster_age_key: the cluster gets its own key (Argo CD and Flux), never the nodes' one")
      (is (
        keyed.sops.secrets.cluster_age_key.sopsFile == keyed.sops.defaultSopsFile
        && !(warnsOfNodesKey keyed)
      ) "decrypted from secrets.yaml by sops-nix on the master; no warning")
      (is (
        lib.hasInfix "=${(master labs.default).sops.age.keyFile} " (master labs.default)
        .systemd.services.nixlab-age-key.script
        && !((master labs.default).sops.secrets ? cluster_age_key)
        && warnsOfNodesKey (master labs.default)
        && warnsOfNodesKey (master labs.flux)
      ) "without it (labs from before): the nodes' key as before, and a warning pointing at split-key")
      (is
        (
          keyedNoGitops.systemd.services.nixlab-k8s-secrets.environment.SOPS_AGE_KEY_FILE
          == keyedNoGitops.sops.secrets.cluster_age_key.path
          &&
            (master labs.no-gitops).systemd.services.nixlab-k8s-secrets.environment.SOPS_AGE_KEY_FILE
            == (master labs.no-gitops).sops.age.keyFile
          && !(warnsOfNodesKey (master labs.no-gitops))
        )
        "without GitOps: the master decrypts them with the cluster's key when there is one (no key leaves the node either way: no warning)"
      )
      (is (
        !((master labs.default).sops.secrets ? cloudflare_token)
      ) "nodes no longer decrypt the cluster's secrets")
    ];

  # Where each value comes from: one value shared by several Secrets,
  # generated values told apart.
  secrets-values =
    let
      env = labs.default.nixidyEnv;
    in
    expect "secrets-values" [
      (is (
        env.config.nixlab.secrets.values.pihole_password.uses == [
          {
            file = "dns-system/externaldns-pihole";
            key = "password";
          }
          {
            file = "pihole-system/pihole-admin";
            key = "password";
          }
        ]
        || lib.length env.config.nixlab.secrets.values.pihole_password.uses == 2
      ) "a value shared by two Secrets is one value (nix run .#secrets -- set updates both)")
      (is (
        env.config.nixlab.secrets.values.pihole_password.source.generate == "hex"
        && env.config.nixlab.secrets.values ? cloudflare_token
        && env.config.nixlab.secrets.values.cloudflare_token.source ? external
      ) "generated values and values from elsewhere are told apart")
    ];

  # Your own secrets (mkFlake's extraSecrets) reach the cluster too.
  extra-secrets = expect "extra-secrets" [
    (is (lib.hasInfix "myapp-credentials" (
      secretsScriptOf
        (mkFlake {
          src = ../../template;
          vars = baseVars;
          secretsFile = builtins.toFile "secrets.yaml" (
            builtins.readFile testSecrets + "myapp_api_key: test\n"
          );
          allowUnencryptedSecrets = true;
          hardwareConfig = _: ../../template/hosts/example/hardware-configuration.nix;
          extraSecrets = [
            {
              namespace = "myapp";
              secretName = "myapp-credentials";
              secretKey = "api-key";
              sopsSecretName = "myapp_api_key";
            }
          ];
        }).nixidyEnvs.x86_64-linux.homelab
    )) "extraSecrets are delivered")
    (is (
      !(lib.elem "myapp" (
        map (o: o.metadata.name) (
          lib.filter (
            o: o.kind == "Namespace"
          ) foreignLab.nixidyEnv.config.applications.nixlab-secrets.objects
        )
      ))
      && lib.hasInfix "myapp-credentials" (secretsScript foreignLab)
    ) "extraSecrets: a namespace its own app declares is left to that app (no shared resource)")
  ];

  # Your Secrets go in nixlab-secrets-apps, at your apps' sync wave: their
  # namespace may be one your app creates. One nobody declares, it creates.
  foreign-namespaces =
    let
      app = foreignLab.nixidyEnv.config.applications.nixlab-secrets-apps;
      namespaces = map (o: o.metadata.name) (lib.filter (o: o.kind == "Namespace") app.objects);
      flux =
        builtins.fromJSON
          (mkTestLab (foreignLabArgs // { overrides.gitops.engine = "flux"; }))
          .nixidyEnv.config.nixidy.extraFiles."flux-apps/Kustomization-nixlab-secrets-apps.yaml".text;
    in
    expect "foreign-namespaces" [
      (is (
        !(lib.elem "myapp" namespaces) && lib.elem "other" namespaces
      ) "the app's namespace isn't declared here (no shared resource); a namespace nobody declares is")
      (is (
        app.syncWave >= foreignLab.nixidyEnv.config.applications.myapp.syncWave
      ) "it syncs with your apps, not before them")
      (is (
        (flux.spec.dependsOn or [ ]) == [ ]
      ) "Flux: it waits for nothing and retries until the namespace exists")
      (is (
        !(lib.any (
          o: o.metadata.name == "myapp"
        ) foreignLab.nixidyEnv.config.applications.nixlab-secrets.objects)
      ) "the platform's Secrets app doesn't touch it")
      # An app with a backed-up volume (its VolSync Secret: the platform's) and
      # a Secret of its own (yours), in one namespace.
      (is (
        let
          apps =
            (mkTestLab {
              overrides.backups = {
                target = "s3://homelab-backup@us-east-1/apps";
                s3Endpoint = "http://192.168.1.1:9000";
                apps.enable = true;
              };
              extraAppModules = [
                (
                  { nixlab, ... }:
                  nixlab.webApp {
                    name = "shop";
                    image = "docker.io/traefik/whoami:v1.11.0";
                    port = 80;
                    storage."/data" = "1Gi";
                    secrets.shop-credentials.api-key = {
                      generate = 32;
                    };
                  }
                )
              ];
            }).nixidyEnv.config.applications;
          declares = app: lib.any (o: o.kind == "Namespace" && o.metadata.name == "shop") apps.${app}.objects;
        in
        declares "nixlab-secrets" && !(declares "nixlab-secrets-apps")
      ) "a namespace with both kinds of Secrets has one owner, nixlab-secrets (no shared resource)")
    ];

}
