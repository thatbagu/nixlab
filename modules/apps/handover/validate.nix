# What's wrong with a chart app's render, for the handover's claims
# (modules/apps/handover).
{ lib }:

{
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
