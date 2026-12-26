# docs/alerts.md, generated from the alert rules themselves (tests/unit/
# docs.nix checks the page is up to date; `nix run .#fix` regenerates it).
# Every alert must carry the annotations the page is made of, or this
# fails, naming the alert and its file:
#   summary      the notification's one line (templates allowed)
#   description  what it means and what to do (templates allowed)
#   when         when it fires, its expression in words (no template: it's
#                the same for every alert it raises)
# Each group's heading and introduction (which feature gives it data) are
# `about` below; a group without one fails too.
{
  lib,
  # lib/helpers/strings.nix's mdCell, for the index table's "Fires when"
  # cell: monitoring/ is in modules/, which (tests/unit/repo.nix
  # no-cross-imports) can't reach into lib/ itself, so the caller
  # (tests/unit/docs.nix) imports it and gives it here.
  strings,
}:

let
  monitoring = import ./default.nix { inherit lib; };
  # The light flavor's essentials, as the cluster loads them (ScrapeJobMissing
  # exists only with scrape jobs: any name will do here).
  essential = import ./rules-essential.nix { scrapeJobs = [ "a-job" ]; };
  kubernetes = import ./kubernetes.nix { inherit lib; };
  native = import ./native.nix { inherit lib; };

  dir = "modules/core/monitoring";
  onRuntimes =
    group:
    if monitoring.runtimesOf.${group} == [ "kubernetes" ] then
      "on Kubernetes"
    else
      "on Kubernetes and without";
  # Every group, in the page's order, with its file and where it's loaded.
  sections = [
    {
      file = "rules.nix";
      inherit (import ./rules.nix) groups;
      loaded = g: onRuntimes g.name;
    }
    {
      file = "rules-leftovers.nix";
      inherit (import ./rules-leftovers.nix) groups;
      loaded = g: onRuntimes g.name;
    }
    {
      file = "rules-isolation.nix";
      inherit (import ./rules-isolation.nix) groups;
      loaded = _: "on Kubernetes, with Cilium";
    }
    {
      file = "rules-essential.nix";
      inherit (essential) groups;
      loaded = _: "on Kubernetes, the light flavor";
    }
    {
      file = "kubernetes.nix";
      groups = kubernetes.ownGroups {
        derived.monitoring.flavor = "full";
        scrapeJobs = [ ];
      };
      loaded = _: "on Kubernetes, the full flavor";
    }
    {
      file = "native.nix";
      groups = native.ownGroups { };
      loaded = _: "without Kubernetes";
    }
  ];

  about = {
    "nixlab.disks" = {
      title = "Disks";
      text = "Every node's disks, from node-exporter and from the disks' own SMART data (smartctl_exporter runs on every node with monitoring on). `ZfsPoolUnhealthy` watches the [NAS](./nas.md)'s pool (`nas.enable`).";
    };
    "nixlab.backups" = {
      title = "Backups";
      text = "With [backups](./backups.md): Longhorn's scheduled backups and the off-site copy (`backups.enable`, `backups.offsite`), [per-app backups](./backups.md#per-app-backups) (`backups.apps`), the master's nightly backup maintenance ([Knowing backups work](./backups.md#knowing-backups-work)) and the control plane's snapshots off-site ([etcd snapshots](./backups.md#the-control-plane-etcd-snapshots), `backups.etcd`). An alert whose data isn't there (that kind of backup is off) never fires.";
    };
    "nixlab.storage" = {
      title = "Storage";
      text = "Longhorn's volumes and disks (`storage.enable`) and its gated updates (`storage.longhorn.autoUpdate`, [Longhorn upgrades](./services.md#longhorn-upgrades)), and a volume the render moves to another storage class.";
    };
    "nixlab.certificates" = {
      title = "Certificates";
      text = "cert-manager's certificates: the gateway's HTTPS.";
    };
    "nixlab.gitops" = {
      title = "GitOps";
      text = "The GitOps controller in use's only (`gitops.engine`): the `Argo*` alerts with Argo CD, `FluxNotReady` with Flux. Longhorn waits for a safe moment to sync on purpose, so its being OutOfSync (or suspended, with Flux) is left out: see `LonghornUpdateHeld`.";
    };
    "nixlab.upgrades" = {
      title = "Upgrades";
      text = "Every node's nightly upgrade (`autoUpgrade`, [Nightly node upgrades](./updates.md#nightly-node-upgrades)) and the catalog images the nodes build ([A missing catalog image switches the node](./updates.md#a-missing-catalog-image-switches-the-node)).";
    };
    "nixlab.native-apps" = {
      title = "Native apps";
      text = "Apps running natively as NixOS services ([Without Kubernetes](./without-kubernetes.md)), next to Kubernetes too.";
    };
    "nixlab.handover" = {
      title = "Switching an app between Kubernetes and native";
      text = "An app moving to the other runtime (`apps.<name>.runtime`) hands its data over. Each alert has a rule per side, told apart by its label `side`: `native` (the node's units) or `kubernetes` (the app's init container, its retire Job).";
    };
    "nixlab.leftovers" = {
      title = "Removed apps";
      text = "What a removed app left behind: its volumes, its backups ([After removing an app](./troubleshooting.md#after-removing-an-app), the `cleanup` settings).";
    };
    "nixlab.isolation" = {
      title = "Isolation";
      text = "With Cilium as the pod network (`network.stack`) and [isolation](./adding-charts.md#apps-are-isolated-from-each-other) on (`networkPolicies.enable`): the connections it refuses, counted by Cilium's agents. (With flannel they're in the node's journal, and `nixlab status` counts them.)";
    };
    "essential.pipeline" = {
      title = "Essentials: the alerting pipeline";
      text = "Prometheus and Alertmanager themselves, and whether alerts can reach you. The full flavor has kube-prometheus-stack's equivalents.";
    };
    "essential.nodes" = {
      title = "Essentials: nodes";
      text = "Every node's space, memory and systemd units. The full flavor has kube-prometheus-stack's equivalents (`NodeSystemdServiceFailed` for failed units).";
    };
    "essential.kubernetes" = {
      title = "Essentials: Kubernetes";
      text = "Nodes, pods, Jobs and volumes. The full flavor has kube-prometheus-stack's equivalents, but `KubeJobFailed`: nixlab's, below.";
    };
    "nixlab.jobs" = {
      title = "Full flavor: Jobs";
      text = "Replaces kube-prometheus-stack's `KubeJobFailed`, which keeps firing for a scheduled job's failed run after a later run succeeded.";
    };
    "nixlab.nodes" = {
      title = "Without Kubernetes: nodes";
      text = "The nodes' own health when there's no cluster (the cluster has the essentials, or kube-prometheus-stack's rules, for these).";
    };
  };

  required = [
    "summary"
    "description"
    "when"
  ];
  # A rule's annotations, checked: every one the page needs.
  checked =
    file: r:
    let
      missing = lib.filter (
        k: !(lib.isString (r.annotations.${k} or null)) || r.annotations.${k} == ""
      ) required;
      at = "${r.alert} in ${dir}/${file}";
    in
    if missing != [ ] then
      throw "alerts: ${at} has no ${
        lib.concatMapStringsSep ", " (k: "`${k}`") missing
      } annotation (docs/alerts.md is made from them: ${dir}/alerts-page.nix)"
    else if lib.hasInfix "{{" r.annotations.when then
      throw "alerts: ${at}: its `when` annotation has a template, but it must read the same for every alert it raises"
    else
      r;

  escape = lib.replaceStrings [ "<" ">" ] [ "&lt;" "&gt;" ];
  # A template in words: {{ $labels.x }} as <x>, {{ $value }} as <value>,
  # {{ if eq $labels.x "y" }} ... {{ else }} ... {{ end }} as "If x is y: ...".
  words =
    at: s:
    lib.concatMapStrings (
      p:
      if lib.isString p then
        escape p
      else
        let
          inner = lib.head p;
          label = builtins.match "\\$labels\\.([a-z_]+)" inner;
          cond = builtins.match "(else )?if eq \\$labels\\.([a-z_]+) \"([^\"]*)\"" inner;
        in
        if label != null then
          "&lt;${lib.head label}&gt;"
        else if builtins.match "\\$value( \\|.*)?" inner != null then
          "&lt;value&gt;"
        else if cond != null then
          "${
            lib.optionalString (lib.head cond != null) " "
          }*If ${lib.elemAt cond 1} is ${lib.elemAt cond 2}:* "
        else if inner == "else" then
          " *Otherwise:* "
        else if inner == "end" then
          ""
        else
          throw "alerts: ${at}: alerts-page.nix can't put {{ ${inner} }} into words"
    ) (builtins.split "\\{\\{ *([^}]*[^ }]) *}}" s);

  # mdBook's heading ids: lower case, the second of a name gets "-1".
  anchor = name: n: lib.toLower name + lib.optionalString (n > 0) "-${toString n}";

  # Every heading, in order: { group; name; rules; same? } (same: an
  # identical rule already shown, by its heading's anchor).
  entries =
    let
      step =
        acc: e:
        let
          n = acc.count.${e.name} or 0;
          same = lib.findFirst (s: s.rules == e.rules) null acc.shown;
          this = e // {
            anchor = anchor e.name n;
            same = if same == null then null else same.anchor;
          };
        in
        {
          count = acc.count // {
            ${e.name} = n + 1;
          };
          shown = acc.shown ++ lib.optional (same == null) this;
          all = acc.all ++ [ this ];
        };
      raw = lib.concatMap (
        s:
        lib.concatMap (
          g:
          let
            rules = map (checked s.file) (lib.filter (r: r ? alert) g.rules);
            names = lib.unique (map (r: r.alert) rules);
          in
          map (name: {
            inherit name;
            group = g.name;
            rules = lib.filter (r: r.alert == name) rules;
          }) names
        ) s.groups
      ) sections;
    in
    (lib.foldl' step {
      count = { };
      shown = [ ];
      all = [ ];
    } raw).all;

  severities = e: lib.concatStringsSep ", " (lib.unique (map (r: r.labels.severity) e.rules));

  index = lib.concatMapStrings (
    e:
    lib.optionalString (e.same == null)
      "| [${e.name}](#${e.anchor}) | ${severities e} | ${
        strings.mdCell (lib.concatMapStringsSep " " (r: r.annotations.when) e.rules)
      } |\n"
  ) entries;

  rule =
    file: r:
    let
      at = "${r.alert} in ${dir}/${file}";
      extra = removeAttrs (r.labels or { }) [ "severity" ];
    in
    lib.optionalString (extra != { })
      "With ${lib.concatStringsSep ", " (lib.mapAttrsToList (k: v: "`${k}=\"${v}\"`") extra)}:\n\n"
    + ''
      - **Severity:** ${r.labels.severity}
      - **For:** ${if r ? for then "`${r.for}`" else "none: it fires as soon as it matches"}
      - **Fires when:** ${escape r.annotations.when}
      - **Message:** ${words at r.annotations.summary}
      - **What it means, what to do:** ${words at r.annotations.description}
    '';

  entry =
    file: e:
    "### ${e.name}\n\n"
    + (
      if e.same != null then
        "The same rule as [${e.name}](#${e.same}) above.\n\n"
      else
        lib.concatMapStringsSep "\n" (rule file) e.rules + "\n"
    );

  section =
    s:
    lib.concatMapStrings (
      g:
      let
        a =
          about.${g.name}
            or (throw "alerts: the group ${g.name} (${dir}/${s.file}) has no heading and introduction in ${dir}/alerts-page.nix (about)");
      in
      ''
        ## ${a.title}

        `${g.name}` (in `${dir}/${s.file}`), loaded ${s.loaded g}. ${a.text}

      ''
      + lib.concatMapStrings (entry s.file) (lib.filter (e: e.group == g.name) entries)
    ) s.groups;

  page = ''
    <!-- Generated from the alert rules by modules/core/monitoring/alerts-page.nix: don't edit by hand.
         Regenerate: nix run .#fix -->
    # Alerts Reference

    Every alert nixlab defines, made from the rules themselves (`${dir}/`). With `monitoring.enable`, Prometheus evaluates them and Alertmanager sends each one that fires to your channels ([Monitoring & Alerts](./monitoring.md#notifications)); its message is the alert's summary, with its description and `when` (this page's "Fires when") next to it.

    - **Severity:** `critical` (act now: data or the whole lab at risk), `warning` (look soon), `info` (to know: nothing breaks). A critical alert silences the matching warnings. `Watchdog` (`none`) is no problem: it's how a dead man's switch knows alerting works.
    - **For:** how long its condition must hold before it fires.
    - **Message:** `<label>` stands for a label of the alert (`<instance>`: the node; `<namespace>`, ...), `<value>` for the value that tripped it.

    Which alerts your lab has follows its settings: each group below says where it's loaded and what gives it data (an alert without data never fires). With the full flavor (`monitoring.flavor = "full"`), kube-prometheus-stack adds its own standard alerts instead of the essentials: see [its runbooks](https://runbooks.prometheus-operator.dev/).

    | Alert | Severity | Fires when |
    |---|---|---|
    ${index}
  ''
  + lib.concatMapStrings section sections;
in
# (One newline at the end, not the last entry's blank line.)
lib.removeSuffix "\n" page
