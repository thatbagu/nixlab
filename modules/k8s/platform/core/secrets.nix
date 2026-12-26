# Kubernetes Secrets, delivered through git still encrypted: each one is a
# SOPS-encrypted Secret manifest in your repo, secrets/k8s/<namespace>/<name>.yaml
# (`nixlab secrets` makes and edits them). nixlab copies them into the
# render as they are, and the GitOps controller decrypts them in the cluster:
# - Flux: its own SOPS support (the Kustomization's `decryption`);
# - Argo CD: KSOPS, a Kustomize plugin in its repo server (backends/gitops/argocd/);
# - without GitOps: the master decrypts and applies them
#   (modules/nixos/cluster/bootstrap/secrets.nix).
# The age key reaches the cluster once, from the master. Decrypted values never
# go through git, CI or the render.
#
# Which Secrets exist and which keys they need comes from k8s/secrets/default.nix,
# extraSecrets and the per-app backups; every file is checked against that
# when the render is evaluated (no key needed: names stay readable).
#
# The files are never parsed and written back by Nix: SOPS' MAC covers the
# order of the keys. Where nixlab adds to a file (a value that isn't secret,
# like a backup's S3 address, or a copy of shared credentials under another
# name), yq edits it, and the file's .sops.yaml rule allows it
# (mac_only_encrypted, and the key in unencrypted_regex).
{
  lib,
  pkgs,
  config,
  vars,
  nixlab,
  userVars,
  secretsDir ? null,
  extraSecrets ? [ ],
  allowUnencryptedSecrets ? false,
  ...
}:

let
  # The GitOps engine in use (gitops/), or null: the master applies them.
  engine = (import ../../backends/gitops { inherit lib; }).selected vars;

  # Per-app backups (app-backups.nix): each volume's restic repository,
  # password and S3 keys, in its namespace: a copy of the shared credentials
  # (secrets/k8s/_shared/backup-credentials.yaml) with the repository added.
  backupVolumes = config.nixlab.backupVolumesResolved;
  repo = vars.backups.appsRepository;
  # The shared credentials' keys, as each copy of them takes them: a value's
  # name, or the literal nixlab adds.
  sharedCredentials = {
    RESTIC_PASSWORD.sopsSecretName = "backup_restic_password";
    AWS_ACCESS_KEY_ID.sopsSecretName = "backup_s3_access_key_id";
    AWS_SECRET_ACCESS_KEY.sopsSecretName = "backup_s3_secret_access_key";
    AWS_DEFAULT_REGION.value = repo.region;
  };
  # A copy of them: the Secret, and the keys it takes.
  credential =
    secret: key: x:
    secret
    // {
      secretKey = key;
      source = "_shared/backup-credentials";
    }
    // x;
  credentialsIn = secret: map (key: credential secret key sharedCredentials.${key});
  credentialKeys = [
    "RESTIC_PASSWORD"
    "AWS_ACCESS_KEY_ID"
    "AWS_SECRET_ACCESS_KEY"
    "AWS_DEFAULT_REGION"
  ];
  backupSecrets = lib.concatMap (
    v:
    let
      secret = {
        inherit (v) namespace;
        secretName = "volsync-${v.claim}";
      };
    in
    [
      (credential secret "RESTIC_REPOSITORY" {
        value = "${repo.base}/${if v.repo or null != null then v.repo else "${v.namespace}-${v.claim}"}";
      })
    ]
    ++ credentialsIn secret credentialKeys
  ) backupVolumes;
  # The runtime switch (modules/apps/handover/app.nix): the bucket's keys and
  # restic's password in each handed-over app's namespace, for its takeover
  # (or, once it runs natively, its retire Job). Without Kubernetes at all,
  # an entry still exists (a pure-native lab, or moving a native app
  # between nodes), but it has no Kubernetes side to deliver this Secret
  # to: nothing to declare here.
  handoverSecrets = lib.optionals vars.kube (
    lib.concatMap (
      e:
      credentialsIn {
        inherit (e) namespace;
        inherit (nixlab.appHandover) secretName;
      } credentialKeys
    ) (lib.attrValues config.nixlab.handovers)
  );
  # Native apps' backups (modules/nixos/native/apps): their nodes read the
  # shared credentials themselves, which a Kubernetes volume's backup may
  # not declare (none backed up on Kubernetes, or no Kubernetes at all).
  # Only for `nixlab secrets`: the cluster gets no Secret of them.
  nativeBackupEntries =
    lib.optionals (config.nixlab.nativeBackups && config.nixlab.nativeApps != { })
      (
        credentialsIn {
          namespace = "nixlab-shared";
          secretName = "backup-credentials";
          nodeOnly = true;
        } (lib.filter (k: sharedCredentials.${k} ? sopsSecretName) (lib.attrNames sharedCredentials)) # the file's keys
      );
  # Your apps' Secrets (nixlab.appSecrets, e.g. from nixlab.webApp's
  # `secrets`): each key names its value, or asks for one generated.
  appSecrets = lib.concatLists (
    lib.mapAttrsToList (
      secretName: a:
      lib.mapAttrsToList (
        key: v:
        let
          value = if builtins.isString v then { name = v; } else v;
        in
        if (value.literal or null) != null then
          {
            inherit (a) namespace;
            inherit secretName;
            secretKey = key;
            value = value.literal;
          }
        else
          {
            inherit (a) namespace;
            inherit secretName;
            secretKey = key;
            sopsSecretName =
              if (value.name or null) != null then value.name else "${a.namespace}_${secretName}_${key}";
          }
          // lib.optionalAttrs ((value.generate or null) != null) { inherit (value) generate; }
          // lib.optionalAttrs ((value.database or null) != null) { inherit (value) database; }
      ) a.keys
    ) config.nixlab.appSecrets
  );
  # Single sign-on: each confidential client's generated secret, once for
  # the app (the Secret sso-<id> in its namespace, yours: its namespace may
  # be your app's) and once for Dex (dexSecrets).
  ssoClients = lib.optionalAttrs vars.features.sso (
    lib.filterAttrs (_: c: !c.public) config.nixlab.sso.clients
  );
  # Dex's copy: a Secret of its own, dex-client-<id> in the VPN's
  # namespace, so a new client only means new files, which the render
  # workflow generates without anyone's key (nixlab secrets sync
  # --generated-only can't add to a file that exists). Labs from before
  # keep it where it is, in wireguard-secrets (its key names are plaintext;
  # the Secret's name is the VPN's: core/vpn keySecret).
  wireguardSecret = nixlab.core.vpn.keySecret;
  wireguardFile = secretsDir + "/${vars.namespaces.wireguard}/${wireguardSecret}.yaml";
  inWireguardSecrets =
    id:
    secretsDir != null
    && builtins.pathExists wireguardFile
    && lib.hasInfix " ${vars.sso.secretKey id}:" (builtins.readFile wireguardFile);
  dexSecrets = lib.mapAttrs (
    id: _:
    if inWireguardSecrets id then
      {
        name = wireguardSecret;
        key = vars.sso.secretKey id;
      }
    else
      {
        name = "dex-client-${id}";
        key = "client-secret";
      }
  ) ssoClients;
  ssoEntry =
    id: x:
    {
      sopsSecretName = vars.sso.valueName id;
      generate = 32;
    }
    // x;
  ssoAppSecrets = lib.mapAttrsToList (
    id: c:
    ssoEntry id {
      inherit (c) namespace;
      secretName = vars.sso.secretName id;
      secretKey = "client-secret";
    }
  ) ssoClients;
  ssoDexSecrets = lib.mapAttrsToList (
    id: d:
    ssoEntry id {
      namespace = vars.namespaces.wireguard;
      secretName = d.name;
      secretKey = d.key;
    }
  ) dexSecrets;
  userSecrets = extraSecrets ++ appSecrets ++ ssoAppSecrets;

  declared =
    import ../../secrets { inherit lib userVars nixlab; }
    ++ userSecrets
    ++ ssoDexSecrets
    ++ backupSecrets
    ++ handoverSecrets;

  # Where each value comes from (secrets/values.nix; an app's own say), and
  # every Secret key carrying it: what `nixlab secrets` works from.
  sources = import ../../secrets/values.nix vars;
  sourceOf =
    e:
    if e ? generate then
      {
        generate = "hex";
        length = e.generate;
      }
      // lib.optionalAttrs (e ? database) { inherit (e) database; }
    else
      sources.${e.sopsSecretName} or (
        let
          m = builtins.match "(.*)_wg_public_key" e.sopsSecretName;
        in
        if m != null then
          { external = "${lib.head m}'s WireGuard public key (wg pubkey)"; }
        else
          { external = "the value of ${e.namespace}/${e.secretName} ${e.secretKey}"; }
      );
  fileOfEntry = e: e.source or "${e.namespace}/${e.secretName}";
  values =
    lib.mapAttrs
      (_: es: {
        source = sourceOf (lib.head es);
        uses = lib.unique (
          map (e: {
            file = fileOfEntry e;
            key = e.secretKey;
          }) es
        );
      })
      (
        builtins.groupBy (e: e.sopsSecretName) (
          lib.filter (e: e ? sopsSecretName) (declared ++ nativeBackupEntries)
        )
      )
    # Values the nodes need and the cluster must never get: in secrets.yaml
    # (file "@nodes"), not secrets/k8s/. backups.appendOnly's prune key, which
    # only the master reads (nixos/cluster/backup-safety.nix).
    // lib.genAttrs nodeValues (n: {
      source = sources.${n};
      uses = [
        {
          file = "@nodes";
          key = n;
        }
      ];
    });
  nodeValues = lib.optionals vars.backups.appendOnly [
    "backup_prune_s3_access_key_id"
    "backup_prune_s3_secret_access_key"
  ];

  # One entry per Secret: its file (relative to secretsDir, without .yaml),
  # the keys that file must have, and the literal values nixlab adds.
  toSecrets =
    list:
    lib.mapAttrsToList (
      _: entries:
      let
        first = lib.head entries;
        fromFile = lib.filter (e: !(e ? value)) entries;
      in
      {
        inherit (first) namespace secretName;
        file = first.source or "${first.namespace}/${first.secretName}";
        shared = first ? source;
        # Read by the nodes only (native apps' backups), not a cluster Secret.
        nodeOnly = first.nodeOnly or false;
        keys = map (e: e.secretKey) fromFile;
        literals = lib.listToAttrs (
          map (e: lib.nameValuePair e.secretKey e.value) (lib.filter (e: e ? value) entries)
        );
        # Each key's value, by name (for: nixlab secrets set <name>).
        legacy = lib.listToAttrs (
          map (e: lib.nameValuePair e.secretKey e.sopsSecretName) (
            lib.filter (e: e ? sopsSecretName) fromFile
          )
        );
      }
    ) (builtins.groupBy (s: "${s.namespace}/${s.secretName}") list);
  secrets = toSecrets declared;

  # A Secret made of literal values only needs no file: it's a plain object.
  plain = lib.filter (s: s.keys == [ ]) secrets;
  # No secrets/k8s/ at all (the template before `nixlab init`): nothing
  # encrypted to deliver yet.
  initialized = secretsDir != null && builtins.pathExists secretsDir;
  encrypted =
    lib.optionals initialized (lib.filter (s: s.keys != [ ]) secrets)
    ++
      lib.warnIf (!initialized && lib.any (s: s.keys != [ ]) secrets)
        "nixlab: no secrets/k8s/ yet, so no Kubernetes Secrets are delivered: run nixlab doctor --fix (or nixlab secrets sync)"
        [ ];

  path = s: secretsDir + "/${s.file}.yaml";
  exists = s: secretsDir != null && builtins.pathExists (path s);

  # What each file says about itself, read without decrypting (names and the
  # SOPS settings are plaintext): one derivation for all the files, by file,
  # as evaluation waits on it (import from derivation).
  metadata = lib.importJSON (
    pkgs.runCommand "nixlab-secrets-metadata.json" { nativeBuildInputs = [ pkgs.yq-go ]; } ''
      {
        echo '{'
        ${lib.concatMapStringsSep "\necho ,\n" (s: ''
          echo ${lib.escapeShellArg (builtins.toJSON s.file)}:
          yq -o json '{"kind": .kind, "metadata": .metadata, "keys": ((.data // {}) * (.stringData // {}) | keys), "sops": .sops}' ${path s}
        '') (lib.filter exists (lib.attrValues byFile))}
        echo '}'
      } > $out
    ''
  );
  parsed = s: metadata.${s.file};

  # Whether a value is set: its key is in a file that exists (key names are
  # plaintext).
  byFile = lib.listToAttrs (map (s: lib.nameValuePair s.file s) encrypted);
  isSet =
    u: byFile ? ${u.file} && exists byFile.${u.file} && lib.elem u.key (parsed byFile.${u.file}).keys;
  # A missing key: what it takes. null: a generated value (or a default) for
  # a file that doesn't exist yet and set nowhere else, which the render
  # workflow generates before rendering (nixlab secrets sync
  # --generated-only). Anything else needs you: a value from elsewhere, or a
  # generated one that only your age key can add (to a file that exists, or
  # copied from the Secret that has it).
  missingKey =
    s: rel: k:
    let
      name = s.legacy.${k} or null;
      v = if name == null then null else values.${name} or null;
      src = v.source or { };
      # The value, and the other half of its key pair.
      related = lib.filter (
        n: n == name || (src ? pair && (values.${n}.source.pair or null) == src.pair)
      ) (lib.attrNames values);
      setElsewhere = lib.any (n: lib.any isSet values.${n}.uses) related;
    in
    if v == null then
      "${rel}: missing key ${k} (set it: nixlab secrets sync)"
    else if !(src ? generate || src ? default) then
      "${rel}: missing key ${k}: ${
        src.external or "a value from elsewhere"
      }. Set it: nixlab secrets set ${name}"
    else if !(exists s) && !setElsewhere then
      null
    else
      "${rel}: missing key ${k}, generated (${name}), which only your age key can add (${
        if exists s then "the file exists already" else "the value is in another Secret already"
      }): run nixlab secrets sync";
  generatedNote = "generated on your next push to main (the render workflow), or now: nixlab secrets sync";

  problems =
    s:
    let
      rel = "secrets/k8s/${s.file}.yaml";
      f = parsed s;
      isEncrypted = f.sops != null;
      unencryptedRegex = if isEncrypted then f.sops.unencrypted_regex or null else null;
      plaintextKey = key: unencryptedRegex != null && builtins.match unencryptedRegex key != null;
      edited = s.shared || s.literals != { };
      needs = lib.filter (m: m != null) (map (missingKey s rel) s.keys);
      generated = lib.filter (k: missingKey s rel k == null) s.keys;
    in
    if !(exists s) then
      [
        "${rel}: missing (the Secret ${s.namespace}/${s.secretName})${
          lib.optionalString (generated != [ ]) "; ${lib.concatStringsSep ", " generated}: ${generatedNote}"
        }"
      ]
      ++ needs
    else
      lib.optional (f.kind != "Secret")
        "${rel}: isn't a Secret (kind: ${toString f.kind}): make it kind: Secret (nixlab secrets edit ${s.file}), or move it out of secrets/k8s/"
      ++
        lib.optional
          (
            !s.shared
            && ((f.metadata.name or null) != s.secretName || (f.metadata.namespace or null) != s.namespace)
          )
          "${rel}: its metadata must be name: ${s.secretName}, namespace: ${s.namespace} (fix it: nixlab secrets edit ${s.file})"
      ++ map (missingKey s rel) (lib.subtractLists f.keys s.keys)
      ++ lib.optional (
        !isEncrypted && !allowUnencryptedSecrets
      ) "${rel}: isn't SOPS-encrypted, and the render is published in git. Encrypt it: sops -e -i ${rel}"
      ++
        lib.optional (isEncrypted && edited && !(f.sops.mac_only_encrypted or false))
          "${rel}: nixlab adds to this file, so it must be encrypted with mac_only_encrypted: true (the template's secrets/k8s/ rule in .sops.yaml); re-encrypt it: sops -d -i ${rel} && sops -e -i ${rel}"
      ++ map (
        k:
        "${rel}: nixlab adds ${k} (not a secret), so its .sops.yaml rule's unencrypted_regex must match ${k}: add it there (the template's .sops.yaml has the rule), then re-encrypt: sops -d -i ${rel} && sops -e -i ${rel}"
      ) (lib.filter (k: isEncrypted && !(plaintextKey k)) (lib.attrNames s.literals))
      ++ map (k: "${rel}: ${k} would be added by nixlab: remove it from the file") (
        lib.intersectLists f.keys (lib.attrNames s.literals)
      );

  errors = lib.concatMap problems encrypted;

  # A workload's pods only read their Secrets when they start: a pod-template
  # annotation that changes with them rolls the pods. The values are
  # encrypted (unknown here), but a changed value changes its file, so the
  # hash is of the files (and the literals nixlab adds) of the Secrets the
  # pods use. (Re-encrypting a file, e.g. for a new key, rolls them too.)
  secretNamesOf =
    spec:
    let
      containers = (spec.containers or [ ]) ++ (spec.initContainers or [ ]);
    in
    lib.unique (
      lib.filter (n: n != null) (
        lib.concatMap (
          v:
          lib.optional (v ? secret) (v.secret.secretName or null)
          ++ map (src: src.secret.name or null) (
            lib.filter (src: src ? secret) ((v.projected or { }).sources or [ ])
          )
        ) (spec.volumes or [ ])
        ++ lib.concatMap (
          c:
          map (e: ((e.valueFrom or { }).secretKeyRef or { }).name or null) (c.env or [ ])
          ++ map (e: (e.secretRef or { }).name or null) (c.envFrom or [ ])
        ) containers
      )
    );
  secretsHash =
    namespace: names:
    let
      used = lib.filter (s: s.namespace == namespace && lib.elem s.secretName names) secrets;
    in
    if used == [ ] then
      null
    else
      builtins.hashString "sha256" (
        builtins.toJSON (
          map (s: {
            inherit (s) secretName literals;
            file =
              if s.keys != [ ] && initialized && exists s then builtins.hashFile "sha256" (path s) else null;
          }) used
        )
      );
  podSecretsHash =
    app: obj:
    if
      lib.elem obj.kind [
        "Deployment"
        "StatefulSet"
        "DaemonSet"
      ]
    then
      secretsHash (obj.metadata.namespace or app.namespace) (
        secretNamesOf ((obj.spec.template or { }).spec or { })
      )
    else
      null;

  # The files as the cluster gets them: <namespace>/<name>.yaml.
  edit =
    s:
    lib.concatStringsSep " | " (
      lib.optionals s.shared [
        ".metadata.name = ${builtins.toJSON s.secretName}"
        ".metadata.namespace = ${builtins.toJSON s.namespace}"
      ]
      ++ lib.mapAttrsToList (k: v: ".stringData.${builtins.toJSON k} = ${builtins.toJSON v}") s.literals
    );
  files = pkgs.runCommand "nixlab-secrets" { nativeBuildInputs = [ pkgs.yq-go ]; } (
    ''
      mkdir -p $out
    ''
    + lib.concatMapStrings (s: ''
      mkdir -p $out/${s.namespace}
      ${
        if edit s == "" then "cp ${path s}" else "yq ${lib.escapeShellArg (edit s)} ${path s} >"
      } $out/${s.namespace}/${s.secretName}.yaml
    '') encrypted
  );

  # Each Secret's namespace, declared by one app only: whichever delivers
  # its Secrets, unless another app declares it itself (e.g. with Pod
  # Security labels). Two declarations of one Namespace make Argo CD report
  # it as shared and keep one of the apps OutOfSync. (Argo CD's managed
  # namespace metadata stays off a namespace declared here: nixidy.nix.)
  others = removeAttrs config.applications [
    "nixlab-secrets"
    "nixlab-secrets-apps"
    "apps"
    "__bootstrap"
  ];
  ownedElsewhere = lib.unique (
    lib.concatLists (
      lib.mapAttrsToList (
        _: app: map (o: o.metadata.name) (lib.filter (o: o.kind == "Namespace") app.objects)
      ) others
    )
  );
  # VolSync's annotation goes on the namespace, whichever app declares it
  # (nixidy.objectTransforms, below).
  needsAnnotation = ns: lib.any (v: v.namespace == ns) backupVolumes;

  # Your Secrets (extraSecrets) go in their own app, nixlab-secrets-apps, at
  # your apps' sync wave: their namespaces may be ones your apps create.
  # (Whether it exists can't depend on the other apps, or the module system
  # would loop.) So do nixlab's in a namespace another app declares, when
  # that app exists: nixlab-secrets syncs first, before that namespace does.
  yours = s: lib.any (e: e.namespace == s.namespace && e.secretName == s.secretName) userSecrets;
  late = s: yours s || (userSecrets != [ ] && lib.elem s.namespace ownedElsewhere);
  appsWave = lib.foldl' lib.max 0 (lib.mapAttrsToList (_: app: app.syncWave) others);

  namespaceObject = ns: {
    apiVersion = "v1";
    kind = "Namespace";
    metadata = {
      name = ns;
      # Never deleted with the app: the namespace belongs to the apps; the
      # Secrets only need it to exist.
      annotations."argocd.argoproj.io/sync-options" = "Prune=false,Delete=false";
    };
  };

  plainObject = s: {
    apiVersion = "v1";
    kind = "Secret";
    metadata = {
      name = s.secretName;
      inherit (s) namespace;
    };
    type = "Opaque";
    stringData = s.literals;
  };

  # One delivering app's content. Its encrypted files are extra files in its
  # directory (never objects: nixidy would rewrite them, breaking the MAC);
  # with GitOps its objects go in objects/ next to them, as nixidy links an
  # app's own directory in whole and extra files couldn't join it.
  # How the engine decrypts them is up to it (gitops/<engine> secretsFiles).
  # skip: namespaces the other delivering app declares (one owner each).
  delivery =
    app: skip: list:
    let
      namespaces = lib.unique (map (s: s.namespace) list);
      own = lib.filter (ns: !(lib.elem ns skip) && !(lib.elem ns ownedElsewhere)) namespaces;
      objects = map namespaceObject own ++ map plainObject (lib.filter (s: lib.elem s plain) list);
      enc = lib.filter (s: lib.elem s encrypted) list;
      fileOf = s: "secrets/${s.namespace}/${s.secretName}.yaml";
    in
    {
      inherit objects;
      extraFiles = lib.optionalAttrs vars.layers.gitops (
        lib.listToAttrs (
          map (
            s:
            lib.nameValuePair "${app}/${fileOf s}" { source = "${files}/${s.namespace}/${s.secretName}.yaml"; }
          ) enc
        )
        # What the engine needs besides the files (Argo CD: KSOPS' Kustomize setup).
        // lib.optionalAttrs (engine != null && enc != [ ]) (
          engine.secretsFiles {
            inherit app;
            objectFiles = map (o: "objects/${o.kind}-${o.metadata.name}.yaml") objects;
            encryptedFiles = map fileOf enc;
          }
        )
      );
    };

  # A namespace with Secrets of both goes to nixlab-secrets (it syncs first).
  platformSecrets = lib.filter (s: !(late s)) secrets;
  platform = delivery "nixlab-secrets" [ ] platformSecrets;
  user = delivery "nixlab-secrets-apps" (lib.unique (map (s: s.namespace) platformSecrets)) (
    lib.filter late secrets
  );
in
{
  options.nixlab.secrets = {
    files = lib.mkOption {
      type = lib.types.package;
      internal = true;
      description = "The encrypted Secret manifests as the cluster gets them (<namespace>/<name>.yaml).";
    };
    declared = lib.mkOption {
      type = lib.types.listOf lib.types.attrs;
      internal = true;
      description = "Every Secret nixlab delivers (and the files only the nodes read, nodeOnly): namespace, secretName, file, keys, literals.";
    };
    values = lib.mkOption {
      type = lib.types.attrsOf lib.types.attrs;
      internal = true;
      description = "Every value, by name: where it comes from, and the Secret keys carrying it.";
    };
    errors = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      internal = true;
      readOnly = true;
      description = "What's wrong with the Secret files (the render refuses them): missing files and keys, each with what it takes.";
    };
  };

  options.nixlab.sso.dexSecrets = lib.mkOption {
    type = lib.types.attrsOf lib.types.attrs;
    internal = true;
    description = "Where Dex reads each confidential client's secret, by client id: { name; key; } of a Secret in the VPN's namespace.";
  };

  options.nixlab.appSecrets = lib.mkOption {
    type = lib.types.attrsOf (
      lib.types.submodule {
        options = {
          namespace = lib.mkOption {
            type = lib.types.str;
            description = "The Secret's namespace (your app's).";
          };
          keys = lib.mkOption {
            type = lib.types.attrsOf (
              lib.types.either lib.types.str (
                lib.types.submodule {
                  options = {
                    name = lib.mkOption {
                      type = lib.types.nullOr lib.types.str;
                      default = null;
                      description = "The value's name (to share it between Secrets).";
                    };
                    generate = lib.mkOption {
                      type = lib.types.nullOr lib.types.ints.positive;
                      default = null;
                      description = "Generate it: this many random bytes, as hex.";
                    };
                    database = lib.mkOption {
                      type = lib.types.nullOr lib.types.str;
                      default = null;
                      description = ''
                        A database's password, which the database keeps from when it
                        was created: how to change it there (`nixlab secrets set`
                        asks before replacing it).
                      '';
                    };
                    literal = lib.mkOption {
                      type = lib.types.nullOr lib.types.str;
                      default = null;
                      description = ''
                        A value already known, not a secret (e.g. a database
                        role's name, which a chart needs in the same Secret
                        as its generated password): put as it is, not
                        generated and never asked for.
                      '';
                    };
                  };
                }
              )
            );
            description = ''
              Each key of the Secret: the name of its value (you're asked for
              it by `nixlab secrets sync`), or { generate = 32; } for a
              random one.
            '';
          };
        };
      }
    );
    default = { };
    description = "Your apps' Kubernetes Secrets, by name (secrets/k8s/<namespace>/<name>.yaml).";
  };

  config = {
    docs.services.secrets.summary = "Secrets as data: generated or your own values, delivered as Kubernetes Secrets.";

    nixlab.sso = { inherit dexSecrets; };

    nixlab.secrets = {
      inherit files values errors;
      declared = secrets ++ toSecrets nativeBackupEntries;
    };

    applications.nixlab-secrets = lib.mkIf (lib.any (s: !(yours s)) secrets) (
      {
        assertions = [
          {
            assertion = errors == [ ];
            message = "nixlab: please fix your Kubernetes Secrets:\n${
              lib.concatMapStrings (e: "  - ${e}\n") errors
            }";
          }
        ];
        namespace = "nixlab-secrets";
        # Before the apps that use the Secrets.
        syncWave = -1;
        sopsDecrypt = true;
        yamls = map builtins.toJSON platform.objects;
      }
      // lib.optionalAttrs vars.layers.gitops {
        output.path = "nixlab-secrets/objects";
        deployPath = "nixlab-secrets";
      }
    );

    applications.nixlab-secrets-apps = lib.mkIf (userSecrets != [ ]) (
      {
        assertions = [
          {
            assertion = errors == [ ];
            message = "nixlab: please fix your Kubernetes Secrets:\n${
              lib.concatMapStrings (e: "  - ${e}\n") errors
            }";
          }
        ];
        namespace = "nixlab-secrets";
        syncWave = appsWave;
        sopsDecrypt = true;
        # Flux: nothing waits for it, and it retries until its namespaces exist.
        syncAlone = true;
        yamls = map builtins.toJSON user.objects;
      }
      // lib.optionalAttrs vars.layers.gitops {
        output.path = "nixlab-secrets-apps/objects";
        deployPath = "nixlab-secrets-apps";
      }
    );

    nixidy.extraFiles = platform.extraFiles // user.extraFiles;

    # VolSync's backup pods may read every file of the apps' volumes: on
    # each namespace with a backed-up volume, on the one app declaring it.
    nixidy.objectTransforms.nixlab-volsync-movers = {
      match = obj: obj.kind == "Namespace" && needsAnnotation obj.metadata.name;
      update = _: { metadata.annotations."volsync.backube/privileged-movers" = "true"; };
    };

    # Every app's workloads (nixlab's, charts', yours) using nixlab's Secrets.
    nixidy.applicationImports = [
      (
        { config, ... }:
        {
          objectTransforms.nixlab-secrets-hash = {
            match = obj: podSecretsHash config obj != null;
            update = obj: {
              spec.template.metadata.annotations."nixlab.dev/secrets-hash" = podSecretsHash config obj;
            };
          };
        }
      )
    ];
  };
}
