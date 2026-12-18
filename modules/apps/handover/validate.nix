# What's wrong with an app's handover overrides, and with a chart app's
# render (the handover's claims); the switches an app can make and whether
# each carries its data (modules/apps/handover).
{ lib }:

let
  docs = "docs/catalog-entries.md, \"Hooks and conversions\"";
  # unknown <where> <given> <known> <what>: a name it doesn't have.
  unknown =
    where: given: known: what:
    map (
      n:
      "${where}${n} isn't ${what}: ${
        if known == [ ] then "it has none" else "it's one of ${lib.concatStringsSep ", " known}"
      } (${docs})"
    ) (lib.subtractLists known (lib.attrNames given));
in
rec {
  # An app's forms, the one place naming them: natively `native` (a NixOS
  # module or a container), on Kubernetes its kind (lib/catalog.nix kindOf:
  # its image, its chart, its NixOS image). A switch is a pair of them,
  # "<from>-><to>", between native and one Kubernetes form (a change
  # between two Kubernetes forms isn't a runtime switch). `image` is a
  # nixlab.app's own.
  forms = {
    native = "native";
    image = "image";
    chart = "chart";
    nixosImage = "nixos-image";
  };
  kubeForms = with forms; [
    image
    chart
    nixosImage
  ];
  # A side's form ("native" or "kubernetes", the runtimes): on Kubernetes
  # its kind.
  formOn = side: kubeForm: if side == "native" then forms.native else kubeForm;
  pairsOf =
    kinds:
    lib.concatMap (k: [
      "${forms.native}->${k}"
      "${k}->${forms.native}"
    ]) kinds;
  # The switch an app on `runtime` makes, its Kubernetes form being
  # `kubeForm`; on a side, the one its retire step (`leaving`) or its
  # takeover hands over.
  pairOf =
    runtime: kubeForm:
    if runtime == "native" then "${kubeForm}->${forms.native}" else "${forms.native}->${kubeForm}";
  otherSide = side: if side == "native" then "kubernetes" else "native";
  pairOn =
    side: leaving: kubeForm:
    pairOf (if leaving then otherSide side else side) kubeForm;
  # convert's names for a direction: the side a switch goes to.
  directions = {
    native = "toNative";
    kubernetes = "toKubernetes";
  };
  directionOfPair =
    pair: if lib.hasSuffix "->${forms.native}" pair then directions.native else directions.kubernetes;
  # Whether a switch carries the data (an override's move): its own
  # move."<pair>", else move's shorthand (enable = false: none does), else
  # it does. { enable; reason (or null); }
  moveFor =
    handover: pair:
    let
      m = handover.move or { };
      p = m.${pair} or m;
    in
    {
      enable = p.enable or true;
      reason = p.reason or null;
    };

  # What's wrong with an app's handover overrides (an entry's
  # catalog/handover/<name>.nix, apps.<name>.handover, a nixlab.app's
  # `handover`): names it doesn't have, a conversion or a hook it can't
  # run. who: "catalog entry <name>", "nixlab.app <name>".
  handoverErrors =
    {
      who,
      handover,
      # The switches it can make (pairsOf its Kubernetes forms): what
      # move, convert may name.
      pairs ? pairsOf kubeForms,
      # What it may have.
      known ? [
        "claims"
        "volumes"
        "convert"
        "move"
        "hooks"
      ],
    }:
    let
      w = "${who}: handover.";
      c = handover.convert or null;
      hk = handover.hooks or null;
      directions' = lib.attrValues directions ++ pairs;
      m = handover.move or null;
      steps = [
        "retire"
        "takeover"
      ];
      hookNames = lib.concatMap (s: [
        "${s}.before"
        "${s}.after"
      ]) steps;
    in
    if !builtins.isAttrs handover then
      [
        "${who}: handover is { volumes; claims; convert; hooks; move; }, not ${builtins.typeOf handover}"
      ]
    else
      unknown w handover known "one of its settings"
      ++ lib.optionals (c != null) (
        lib.optional (
          !(c ? volumes)
        ) "${w}convert needs its volumes (convert.volumes = [ \"<volume>\" ];): those it converts"
        ++ unknown "${w}convert." c (
          [
            "volumes"
            "dump"
            "load"
            "exclude"
            "packages"
            "image"
          ]
          ++ directions'
        ) "a conversion's setting"
        ++ lib.concatMap (
          d:
          lib.optionals (c ? ${d}) (
            unknown "${w}convert.\"${d}\"." c.${d} [
              "dump"
              "load"
              "exclude"
            ] "a direction's setting (its dump, load and exclude: packages and image are the conversion's)"
          )
        ) directions'
      )
      ++ lib.optionals (m != null) (
        if !builtins.isAttrs m then
          [
            "${w}move is { enable = false; reason = \"...\"; } (no switch carries its data), or one per switch: move.\"<from>-><to>\" = { ... } (${lib.concatStringsSep ", " pairs})"
          ]
        else
          unknown "${w}move." m (
            [
              "enable"
              "reason"
            ]
            ++ pairs
          ) "a switch it can make (or enable, reason: for all of them)"
          ++ lib.concatMap (
            p:
            unknown "${w}move.\"${p}\"." m.${p} [
              "enable"
              "reason"
            ] "a switch's setting"
          ) (lib.filter (p: m ? ${p}) pairs)
      )
      ++ lib.optionals (hk != null) (
        unknown "${w}hooks." hk
          (
            steps
            ++ [
              "packages"
              "image"
              "envFrom"
              "switches"
            ]
          )
          "a hook's step (the hooks are ${lib.concatStringsSep ", " hookNames}; with packages, image, envFrom and switches)"
        ++ lib.concatMap (
          s:
          lib.optionals (hk ? ${s}) (
            unknown "${w}hooks.${s}." hk.${s} [
              "before"
              "after"
            ] "a hook (the hooks are ${lib.concatStringsSep ", " hookNames})"
            ++
              lib.concatMap
                (
                  when:
                  let
                    v = hk.${s}.${when};
                    n = "${w}hooks.${s}.${when}";
                  in
                  lib.optionals (hk.${s} ? ${when}) (
                    if builtins.isString v then
                      [ ]
                    else if lib.isDerivation v then
                      [
                        "${n}: a script (a derivation) runs only natively (its store path isn't in a Kubernetes container): ${n}.native = <it>, with a string for kubernetes"
                      ]
                    else if builtins.isAttrs v then
                      unknown "${n}." v [
                        "native"
                        "kubernetes"
                      ] "a side"
                      ++
                        lib.concatMap
                          (
                            side:
                            lib.optional
                              (v ? ${side} && !(builtins.isString v.${side} || side == "native" && lib.isDerivation v.${side}))
                              "${n}.${side} is shell (a string${
                                lib.optionalString (side == "native") ", or a script derivation"
                              }), not ${builtins.typeOf v.${side}}"
                          )
                          [
                            "native"
                            "kubernetes"
                          ]
                    else
                      [
                        "${n} is shell (a string), or { native = \"...\"; kubernetes = \"...\"; } for each side's own, not ${builtins.typeOf v}"
                      ]
                  )
                )
                [
                  "before"
                  "after"
                ]
          )
        ) steps
        ++
          lib.optional (hk ? packages && !lib.isFunction hk.packages)
            "${w}hooks.packages is a function, pkgs: [ pkgs.<package> ] (what the hooks need on PATH natively)"
        ++ lib.optional (
          hk ? image && !builtins.isString hk.image
        ) "${w}hooks.image is an image reference (a string): the image its hooks run in on Kubernetes"
        ++
          lib.optional (hk ? envFrom && !builtins.isList hk.envFrom)
            "${w}hooks.envFrom is a list of Kubernetes envFrom entries ([ { secretRef.name = \"<secret>\"; } ])"
        ++ (
          if !(hk ? switches) then
            [ ]
          else if !builtins.isList hk.switches then
            [
              "${w}hooks.switches is a list of the switches its hooks run on ([ \"native->chart\" \"chart->native\" ]: ${lib.concatStringsSep ", " pairs})"
            ]
          else
            map (
              p:
              "${w}hooks.switches: ${toString p} isn't a switch it can make: it's one of ${lib.concatStringsSep ", " pairs} (${docs})"
            ) (lib.filter (p: !(builtins.isString p && lib.elem p pairs)) hk.switches)
        )
      );

  # Whether its hooks run on the switches an app with this Kubernetes form
  # makes (hooks.switches: those they run on; none given: every one).
  hooksFor =
    hooks: kubeForm:
    if hooks == null || !(hooks ? switches) then
      hooks
    else if lib.any (p: lib.elem p hooks.switches) (pairsOf [ kubeForm ]) then
      hooks
    else
      null;

  # What's wrong with an app's one-sided volumes (kubernetes = null: native
  # only, volumes.nix): a volume needs a side, a conversion can't load
  # into one the other side doesn't have, its Kubernetes settings don't
  # apply, and only the app's hooks carry its content (retire.before on
  # the side it leaves, takeover.before on the side it reaches). volumes:
  # volumesOf's.
  oneSidedErrors =
    {
      who,
      volumes,
      convert ? null,
      hooks ? null,
    }:
    let
      w = "${who}: volumes.";
      oneSided = lib.filter (v: v.kubernetes == null) (lib.attrValues volumes);
      hasHook = lib.any (s: hooks.${s}.before or null != null) [
        "retire"
        "takeover"
      ];
    in
    lib.concatMap (
      v:
      lib.optional (
        v.native == null
      ) "${w}${v.name} has a path on neither side (native, kubernetes): give it one"
      ++
        lib.optional (v.native != null && convert != null && lib.elem v.name (convert.volumes or [ ]))
          "${w}${v.name} is native only (kubernetes = null): a conversion can't name it (convert.volumes), the other side has nowhere to load it. Carry its content in a volume both sides have, with hooks (${docs})"
      ++
        lib.optional (v.native != null && (v.subPath.kubernetes != "" || v.owner.kubernetes != null))
          "${w}${v.name} is native only (kubernetes = null): its subPath.kubernetes and owner.kubernetes don't apply"
    ) oneSided
    ++
      lib.optional (lib.any (v: v.native != null) oneSided && (hooks == null || !hasHook))
        "${w}${
          lib.concatMapStringsSep ", " (v: v.name) (lib.filter (v: v.native != null) oneSided)
        }: native only (kubernetes = null), so a switch doesn't carry ${
          if lib.length oneSided > 1 then "their" else "its"
        } content: its hooks do (hooks.retire.before puts it in a volume both sides have, hooks.takeover.before takes it from there), and it has none. Give it those hooks, or say its data isn't carried (move.enable = false, or fresh = true) (${docs})";

  # What's wrong with a chart app's render (its objects): its workloads must
  # mount nixlab's claims (claims: their names), and the chart make no
  # claim of its own (one ignoring the value that takes nixlab's would keep
  # its data out of backups and of the runtime switch). nixlab's claims are
  # labelled nixlab.dev/volume; a StatefulSet's volumeClaimTemplates count
  # as the names they generate for its pod 0.
  chartClaimErrors =
    {
      name,
      objects,
      claims,
    }:
    let
      workloads = lib.filter (
        o:
        lib.elem o.kind [
          "Deployment"
          "StatefulSet"
          "DaemonSet"
        ]
      ) objects;
      mountedBy =
        w:
        map (v: v.persistentVolumeClaim.claimName) (
          lib.filter (v: v ? persistentVolumeClaim) (w.spec.template.spec.volumes or [ ])
        )
        ++ map (t: "${t.metadata.name}-${w.metadata.name}-0") (w.spec.volumeClaimTemplates or [ ]);
      mounted = lib.unique (lib.concatMap mountedBy workloads);
      own = lib.filter (
        o: o.kind == "PersistentVolumeClaim" && !((o.metadata.labels or { }) ? "nixlab.dev/volume")
      ) objects;
    in
    map (
      c:
      "${name}: no workload of its chart mounts nixlab's claim ${c} (does the chart take it through the value its claims.<volume> names?)"
    ) (lib.subtractLists mounted claims)
    ++ map (
      c:
      "${name}: its chart mounts the claim ${c}, which isn't nixlab's (give it a volume, and the value that takes it: claims.<volume>)"
    ) (lib.subtractLists claims mounted)
    ++ map (
      o:
      "${name}: its chart makes a claim of its own, ${o.metadata.name} (nixlab makes an app's claims: give the chart nixlab's through claims.<volume>)"
    ) own;
}
