# docs/catalog.md, generated from the catalog's entries (tests/unit/docs.nix
# checks the page is up to date).
{
  lib,
  # modules/apps/handover and modules/interfaces.nix (lib/ no longer
  # reaches into modules/ itself): given by the caller (tests/labs.nix),
  # which is free to import modules/ directly.
  handover,
  interfaces,
}:

let
  nixlabLib = import ../lib { inherit lib handover interfaces; };
  cat = nixlabLib.catalog;
  catalog = cat.entries;
  byCategory = builtins.groupBy (n: catalog.${n}.meta.category) (lib.attrNames catalog);
  inherit (nixlabLib.strings) mdCell;
  row =
    n:
    let
      m = catalog.${n}.meta;
    in
    "| [${mdCell (m.title or n)}](#app-${n}) | ${mdCell m.description}${
      lib.optionalString (m ? guide) " See [${n}](${m.guide})."
    } | ${
      lib.concatMapStringsSep ", " (
        r:
        if r == "kubernetes" && cat.kinds.${n} != "module" then
          "kubernetes (${cat.kindLabels.${cat.kinds.${n}}})"
        else
          r
      ) (cat.runtimesOf catalog.${n})
    } | ${m.exposure or "lan"} | ${if m ? sso then "yes" else ""} | ${
      lib.concatStringsSep "<br>" (
        lib.mapAttrsToList (
          s: o:
          "`${s}` (${o.type.description}, default `${builtins.toJSON o.default}`): ${mdCell o.description}"
        ) (catalog.${n}.settings or { })
      )
    } |";
  # One section per app (anchor `app-<name>`, mdBook-safe): what it is, its
  # enable line, its own settings (typed: settings), the settings every
  # catalog app has (with this entry's own values: runtimesOf's choices,
  # its exposure default, and whether it has single sign-on) and its data
  # (volumes). Each setting links to its place in the Settings Reference
  # (docs/options/apps.md, modules/vars/doc.nix's anchors): an entry's own
  # setting (dataSize, mirrors, ...) by its real name, the settings every
  # app has (declared once, generically, for every app's name) by the
  # literal "apps.<name>.<setting>" their anchor keeps.
  ownAnchor = n: setting: "options/apps.html#apps.${n}.${setting}";
  commonAnchor = setting: "options/apps.html#apps.<name>.${setting}";
  ownSettingRow =
    n: s: o:
    "| [`${s}`](${ownAnchor n s}) | ${mdCell o.type.description} | `${builtins.toJSON o.default}` | ${mdCell o.description} |";
  # The settings every catalog app has (modules/vars/options.nix), each
  # with this entry's own value: runtime's choices (runtimesOf), exposure's
  # default, and (only when it supports single sign-on) sso's. auth,
  # allowFrom, calls and vpnGroups are the same for every app (their
  # defaults don't depend on the entry), so they're not repeated here.
  commonSettingRow = setting: value: "| [`${setting}`](${commonAnchor setting}) | ${value} |";
  commonSettingRows =
    n:
    let
      m = catalog.${n}.meta;
    in
    [
      (commonSettingRow "runtime" (lib.concatStringsSep ", " (cat.runtimesOf catalog.${n})))
      (commonSettingRow "exposure" "default `\"${m.exposure or "lan"}\"`")
      (commonSettingRow "auth" "off by default")
    ]
    ++ lib.optional (m ? sso) (commonSettingRow "sso" "on by default")
    ++ [
      (commonSettingRow "allowFrom" "none by default")
      (commonSettingRow "calls" "none by default")
      (commonSettingRow "vpnGroups" "every VPN user by default")
    ];
  appSection =
    n:
    let
      m = catalog.${n}.meta;
      settings = catalog.${n}.settings or { };
      vols = (data.${n} or { }).volumes or { };
    in
    ''
      <a id="app-${n}"></a>
      ### ${mdCell (m.title or n)}

      ${mdCell m.description}

      [Homepage](${m.homepage})${lib.optionalString (m ? guide) " · [Guide](${m.guide})"}.

      ```nix
      apps.${n}.enable = true;
      ```
    ''
    + lib.optionalString (settings != { }) ''

      **Its own settings**

      | Setting | Type | Default | Description |
      |---|---|---|---|
      ${lib.concatStringsSep "\n" (lib.mapAttrsToList (s: o: ownSettingRow n s o) settings)}
    ''
    + ''

      **Settings every app has**

      | Setting | For ${mdCell (m.title or n)} |
      |---|---|
      ${lib.concatStringsSep "\n" (commonSettingRows n)}
    ''
    + lib.optionalString (vols != { }) ''

      **Its data**

      | Volume | Size | Backed up |
      |---|---|---|
      ${lib.concatStringsSep "\n" (
        lib.mapAttrsToList (v: x: "| `${v}` | `${x.size}` | ${if x.backup then "yes" else "no"} |") vols
      )}
    '';
  # An entry's own prose (catalog/docs/<name>.nix, merged into meta.docs by
  # lib/catalog.nix): intro, firstSteps (numbered), notes and upgrade
  # (bulleted), data, each left out when the entry has none.
  entryDocs = n: catalog.${n}.meta.docs or { };
  withEntryDocs = lib.filter (n: entryDocs n != { }) (lib.attrNames catalog);
  entryDocsSection =
    n:
    let
      d = entryDocs n;
      parts =
        lib.optional (d ? intro) d.intro
        ++ lib.optional ((d.firstSteps or [ ]) != [ ]) (
          lib.concatImapStringsSep "\n" (i: s: "${toString i}. ${s}") d.firstSteps
        )
        ++ lib.optional ((d.notes or [ ]) != [ ]) (lib.concatMapStringsSep "\n" (s: "- ${s}") d.notes)
        ++ lib.optional ((d.upgrade or [ ]) != [ ]) (
          lib.concatMapStringsSep "\n" (u: "- since ${u.since}: ${u.text}") d.upgrade
        )
        ++ lib.optional (d ? data) d.data;
    in
    "### ${n}\n\n${lib.concatStringsSep "\n\n" parts}";
  # Data and switching, from the catalog's data (lib/catalog.nix
  # dataAndSwitching).
  data = cat.dataAndSwitching;
  withData = lib.attrNames data;
  side =
    path: sub:
    if path == null then "" else "`${path}`" + lib.optionalString (sub != "") " (its `${sub}/`)";
  dataRow =
    n:
    let
      d = data.${n};
      vols = d.volumes;
      overrides =
        lib.optional (d.claims != { })
          "claims: ${
            lib.concatStringsSep ", " (
              lib.mapAttrsToList (
                v: c: "`${v}` → ${if c ? value then "`${c.value}`" else "`${c.name}` (the chart's name)"}"
              ) d.claims
            )
          }"
        ++ lib.concatLists (
          lib.mapAttrsToList (
            v: x:
            lib.optional (x.owner.native != null || x.owner.kubernetes != null)
              "`${v}` owned by ${
                lib.concatStringsSep ", " (
                  lib.optional (x.owner.native != null) "`${x.owner.native}` natively"
                  ++ lib.optional (x.owner.kubernetes != null) "`${x.owner.kubernetes}` on Kubernetes"
                )
              }"
            ++
              lib.optional (x.exclude != [ ])
                "`${v}` leaves out ${lib.concatMapStringsSep ", " (e: "`${e}`") x.exclude}"
          ) vols
        )
        ++
          lib.optional (d.convert != null)
            "converted (${lib.concatMapStringsSep ", " (v: "`${v}`") d.convert.volumes})";
    in
    lib.concatMapStringsSep "\n" (
      v:
      let
        x = vols.${v};
        first = v == lib.head (lib.attrNames vols);
      in
      "| ${if first then n else ""} | `${v}` (${x.size}${
        lib.optionalString (!x.backup) ", not backed up"
      }) | ${side x.native x.subPath.native} | ${side x.kubernetes x.subPath.kubernetes} | ${
        if first then lib.concatStringsSep "; " overrides else ""
      } | ${
        if !first then
          ""
        else if !d.twoSided then
          "one runtime"
        else if d.movable then
          "yes"
        else
          "no: ${toString d.reason}"
      } |"
    ) (lib.attrNames vols);
in
''
  <!-- Generated from catalog/ by catalog/_page.nix: don't edit by hand.
       Regenerate: nix build .#checks.x86_64-linux.catalog-reference -o result && cp result docs/catalog.md -->
  # App Catalog

  Popular self-hosted apps, each turned on with one line in `vars.nix`:

  ```nix
  apps.jellyfin.enable = true;
  ```

  Each app is then at `https://<name>.<domain>` through the gateway (or the `host` you give it), with its data kept and backed up like any app. How it runs follows your lab:

  - **With Kubernetes** (`kubernetes.enable`, the default): as a pod, with failover and replicated storage.
  - **Without Kubernetes:** natively, as a NixOS service on your first master (or the `node` you give it).

  An app with a Kubernetes side of its own (`chart` or `image` in the Runs column) runs its upstream Helm chart or official image there, with the same defaults as its NixOS form. One without (`NixOS image` in the Runs column) runs on Kubernetes only if you allow it, as a fallback: `apps.<name>.nixosImage = true` runs its NixOS configuration, booted under systemd, in a pod ([NixOS images](#nixos-images)). Otherwise, in a lab with Kubernetes, turning it on is an error until you pick: `runtime = "native"`, or `nixosImage = true`.

  `apps.<name>.runtime` picks the other one for an app (e.g. a native Jellyfin on the node with the GPU, in a Kubernetes lab). An app that runs only natively runs natively next to k3s by itself (no failover: `nixlab status` notes it); one that runs only on Kubernetes needs `kubernetes.enable`.

  Every app here is tested: it comes up, answers over HTTPS through the gateway, and again after a restart (`vm-catalog-*`).

  | Setting | What it does |
  |---|---|
  | `apps.<name>.enable` | Run it. |
  | `apps.<name>.host` | Where it's reached (default `<name>.<domain>`). |
  | `apps.<name>.runtime` | `"kubernetes"` or `"native"` (default: kubernetes when the lab runs k3s). |
  | `apps.<name>.node` | The node it runs on, by hostname (natively: default the first master; on Kubernetes: pins it). |
  | `apps.<name>.native` | Your NixOS settings for it, over the entry's: natively, and in its NixOS image on Kubernetes. |
  | `apps.<name>.nixosImage` | For an app without a Kubernetes side of its own (`NixOS image` in the Runs column): `true` allows it on Kubernetes as a NixOS image. Ignored (with a warning) for one that has one. |
  | `apps.<name>.kubernetes` | For an app with a Kubernetes side of its own (`chart` or `image` in the Runs column): your Helm values, or `nixlab.webApp` arguments (`env`, `args`, ...), over the entry's. |
  | `apps.<name>.exposure` | Who can reach it: `"public"` (anyone), `"lan"` (your LAN and the VPN), `"vpn"` (only VPN users, through the VPN: needs `vpn.enable`) or `"none"` (no route). Default: the app's own (the "Reached by" column below), or `"public"` for a host under one of `edge.domains`. See [Who can reach an app](./adding-charts.md#who-can-reach-an-app-exposure). |
  | `apps.<name>.vpnGroups` | With `exposure = "vpn"`: only these VPN groups' users (`[ "family" ]`); default every VPN user. |
  | `apps.<name>.auth` | `true`: a login page in front ([vars.nix `auth`](./adding-charts.md#requiring-a-login)), on Kubernetes. For apps without a login of their own, reached only from a browser. |
  | `apps.<name>.sso` | For the apps with "yes" in the SSO column: with [single sign-on](./sso.md) (`sso.enable`), on Kubernetes, the app signs VPN users in through it, set up by nixlab (its client registered with Dex, its secret generated). On by default there; `false` turns it off. |

  ### Changing anything else

  Each runtime has its own overrides, in its own words, over the entry's values (which are defaults), so you set only what you want different:

  - `apps.<name>.native`: NixOS settings, merged into the app's NixOS service: natively on its node, or in its NixOS image on Kubernetes (`kubernetes (NixOS image)` in the Runs column).
  - `apps.<name>.kubernetes`: for an app with a Kubernetes side of its own (`kubernetes (chart)` or `kubernetes (image)`): Helm values over the entry's for a chart, `nixlab.webApp` arguments (`env`, `args`, `resources`, ...) for an image.

  ```nix
  apps.vaultwarden = {
    enable = true;
    # Natively (its NixOS module):
    native.services.vaultwarden.config = { SMTP_HOST = "smtp.example.com"; SMTP_FROM = "vault@example.com"; };
    # On Kubernetes (its image's environment):
    kubernetes.env = { SMTP_HOST = "smtp.example.com"; SMTP_FROM = "vault@example.com"; };
  };
  ```

  An override for the side an app doesn't run on is kept (it applies once you switch) and warned about at build time. The NixOS options are the app's module's (search them at [search.nixos.org/options](https://search.nixos.org/options)). For anything beyond settings: natively, a NixOS module of your own in `flake.nix` (`extraNixosModules`); for the Kubernetes objects, an app module of your own in `apps/` (it can set `applications.<name>`).

  ### Entries of your own

  An app nixlab doesn't have, or your own take on one it has: a file in your repo's `catalog/` (mkFlake picks the directory up: `extraCatalog`), in the same format as nixlab's, wins over nixlab's entry of the same name. See [Writing a catalog entry](./catalog-entries.md).

  ### NixOS images

  An app without a Kubernetes side of its own can still run on Kubernetes, if you allow it (`apps.<name>.nixosImage = true`): its NixOS configuration (the entry's, with your `apps.<name>.native`) becomes a container image whose entrypoint is systemd, built on your nodes (no registry), with its data at the same paths as natively. So every unit runs as it does natively: its timers, restarts, ordering, credentials and sandboxing (what systemd can apply in a container). `nixlab status`, `nixlab status --offline` and the Deployment's label `nixlab.dev/kind: nixos-image` say which apps run this way.

  **The nodes switch by themselves when you turn on or change an app with a NixOS image.** Each node builds the image when it switches to your configuration (it's never pulled: it's in no registry), but your apps' render reaches the cluster within minutes of a push, before the nodes' nightly upgrade, so the new pod first waits in `ErrImageNeverPull`. Within a few minutes the node it's on notices, switches to `main` by itself, and the pod starts (nightly mode with Kubernetes: `autoUpgrade.imageSwitch`, on by default; no reboot, and not while the rollout is held). That switch brings all of `main` to that node, not only the image: other changes you pushed reach it then rather than at night. `nix run .#upgrade` does it at once, on every node. A change that rebuilds the image (the entry's, your `apps.<name>.native`, a new nixlab or nixpkgs) goes the same way; with `autoUpgrade.mode = "continuous"` the nodes switch to every commit anyway. Until the node has it, `nixlab status` says `catalog image <app>:<tag> ... is not on its node yet`; if it still hasn't after 15 minutes (the switch failed, or `imageSwitch = false`), the alert `NixlabCatalogImageMissing` fires. See [Updates](./updates.md#a-missing-catalog-image-switches-the-node).

  To see what its units do: `nixlab logs <app>` (`-f` to follow): its pod's console, the journal of the whole system.

  The pod gets no privileges: the default capabilities, no privilege escalation, the RuntimeDefault seccomp profile. What systemd needs beyond a plain container is a writable cgroup of its own (only its own: a private cgroup namespace, which can't raise its limits): a containerd runtime on every Kubernetes node gives it, `nixlab-systemd`, picked by the RuntimeClass of the same name. The pod has a terminal (the journal: `kubectl logs`), `/run` and `/tmp` of its own, and a minute to stop its units; its health path restarts it when the app stops answering.

  Without the privilege to make mount namespaces, systemd can't apply these unit settings, and an app using one is refused at build time, naming the unit and the setting (override it in `apps.<name>.native`, or run the app natively): ${
    lib.concatMapStringsSep ", " (k: "`${k}`") nixlabLib.oci.refused
  } (`BindPaths` and `BindReadOnlyPaths` binding a path onto another). Sandboxing that needs one (`ProtectSystem`, `PrivateTmp`, ...) is skipped by systemd, the pod's own isolation holding instead; `PrivateUsers` is turned off.

  ${lib.concatStrings (
    lib.mapAttrsToList (cat: names: ''

      ## ${cat}

      | App | What it is | Runs | Reached by | SSO | nixlab's settings for it |
      |---|---|---|---|---|---|
      ${lib.concatMapStringsSep "\n" row names}
    '') byCategory
  )}

  ## Apps

  One section per app, each with its own settings (if it has any), the settings every app has (with this one's own values) and its data.

  ${lib.concatMapStringsSep "\n\n" appSection (lib.attrNames catalog)}

  ## Getting started

  For an entry without one, the table above and its settings are all there is.

  ${lib.concatMapStringsSep "\n\n" entryDocsSection withEntryDocs}

  ## Data and switching

  Each app's data is its volumes: on Kubernetes each one is the claim `<app>-<volume>` nixlab makes (a chart is given it through one of its values), natively a path on its node; both sides back it up into the same restic repository, `<namespace>-<app>-<volume>`. When an app's `runtime` changes, its data goes along ([Switching an app between Kubernetes and native](./catalog-entries.md#switching-an-app-between-kubernetes-and-native)): the side it leaves hands each volume over, the side it reaches restores it before the app starts. What an app needs beyond that is in its entry's `catalog/handover/<name>.nix` (the Overrides column), and `apps.<name>.handover` adds yours.

  | App | Volume | Natively | On Kubernetes | Overrides | Moves |
  |---|---|---|---|---|---|
  ${lib.concatMapStringsSep "\n" dataRow withData}
''
