# Natively (runtime = "native"), nixlab.webApp's settings that carry over:
# as Podman options for the container, or its route's headers (on the
# gateway either way). Every other setting is an error naming it, rather
# than dropped without a word (`errors`: the caller stops on them).
# `own`: the settings the caller handles itself; `container`: false for a
# NixOS-module app (no container).
{ lib }:

let
  # A Kubernetes quantity as bytes ("512Mi", "1G", "1048576"), or null.
  bytesOf =
    q:
    let
      m = builtins.match "([0-9]+)(Ki|Mi|Gi|Ti|k|M|G|T)?" (toString q);
      unit = {
        "" = 1;
        Ki = 1024;
        Mi = 1024 * 1024;
        Gi = 1024 * 1024 * 1024;
        Ti = 1024 * 1024 * 1024 * 1024;
        k = 1000;
        M = 1000 * 1000;
        G = 1000 * 1000 * 1000;
        T = 1000 * 1000 * 1000 * 1000;
      };
    in
    if m == null then
      null
    else
      lib.toInt (lib.head m) * unit.${if lib.elemAt m 1 == null then "" else lib.elemAt m 1};
  # A CPU quantity ("500m", "2", "0.5") as Podman's --cpus ("0.500"), or null.
  cpusOf =
    q:
    let
      milli = builtins.match "([0-9]+)m" (toString q);
      whole = builtins.match "([0-9]+)(\\.([0-9]{1,3}))?" (toString q);
      m =
        if milli != null then
          lib.toInt (lib.head milli)
        else if whole != null then
          lib.toInt (lib.head whole) * 1000
          + (
            if lib.elemAt whole 2 == null then 0 else lib.toInt (lib.substring 0 3 (lib.elemAt whole 2 + "00"))
          )
        else
          null;
      frac = toString (lib.mod m 1000);
    in
    if m == null then null else "${toString (m / 1000)}.${lib.fixedWidthString 3 "0" frac}";
in
{
  who,
  args,
  own,
  container ? true,
}:
let
  given = lib.attrNames (removeAttrs args own);
  res = args.resources or { };
  resErrors = lib.concatLists (
    lib.mapAttrsToList (
      kind: v:
      if
        !(lib.elem kind [
          "limits"
          "requests"
        ])
      then
        [ "resources.${kind}: only limits and requests" ]
      else
        lib.concatLists (
          lib.mapAttrsToList (
            r: q:
            if r == "memory" then
              lib.optional (bytesOf q == null)
                "resources.${kind}.memory = \"${toString q}\": write it as a whole number with Ki, Mi, Gi (or k, M, G)"
            else if r == "cpu" then
              lib.optional (cpusOf q == null)
                "resources.${kind}.cpu = \"${toString q}\": write it as cores (\"0.5\", \"2\") or millicores (\"500m\")"
            else
              [ "resources.${kind}.${r}: only cpu and memory work natively" ]
          ) v
        )
    ) res
  );
  # Container settings (the caller or podmanOptions below take them).
  containerOnly = [
    "command"
    "args"
    "devices"
    "resources"
    "runAsUser"
    "hostAliases"
  ];
  refused = {
    vpnEgress = "the VPN egress (gluetun, its kill switch) runs only in a Kubernetes pod: natively the app's traffic would go out directly. Keep the app on Kubernetes";
    routeRules = "full HTTPRoute rules need the Kubernetes gateway: use responseHeaders, or keep the app on Kubernetes";
    sidecars = "more containers are Kubernetes containers: use nixlab.composeApp (its other services run next to the app natively), or another nixlab.app";
    extraResources = "these are Kubernetes objects";
    extraVolumes = "Kubernetes volumes: natively, data goes in state";
    extraMounts = "Kubernetes volume mounts: natively, data goes in state";
    initContainers = "these are Kubernetes containers: natively, use a oneshot in the app's nixos module";
    claims = "volumes are state natively";
    mounts = "volumes are state natively";
    storage = "nixlab.app's volumes are state";
    ingressAnnotations = "it was removed in v1.7: use responseHeaders";
    container = "it's a Kubernetes container's fields";
    auth = "the login runs in the Kubernetes gateway: keep the app on Kubernetes, or reach it over the VPN only";
  };
  # Values that mean nothing natively are fine: anything else isn't.
  noop = {
    replicas = 1;
    serviceAccountToken = false;
    preferWorkers = null; # any: the node is set
  };
  errorOf =
    k:
    if lib.elem k containerOnly then
      (
        if container then
          null
        else
          "${k} is for a container (image): with a NixOS module, set its equivalent in the module (e.g. systemd.services.<name>.serviceConfig: MemoryMax, CPUQuota, User, DeviceAllow)"
      )
    else if k == "responseHeaders" then
      null
    else if noop ? ${k} then
      (
        if noop.${k} == null || args.${k} == noop.${k} then
          null
        else
          "${k} = ${builtins.toJSON args.${k}} isn't available natively (one copy on one node, no Kubernetes API)"
      )
    else if refused ? ${k} then
      "${k} isn't available natively: ${refused.${k}}"
    else
      "${k}: unknown setting";
  errors =
    lib.filter (e: e != null) (map errorOf given)
    ++ lib.optionals (container && args ? resources) resErrors;
  limits = res.limits or { };
  requests = res.requests or { };
  hostAliases = args.hostAliases or [ ];
in
{
  errors = map (e: "${who} (runtime = \"native\"): ${e}") errors;
  podmanOptions =
    lib.optional (limits ? memory) "--memory=${toString (bytesOf limits.memory)}"
    ++ lib.optional (requests ? memory) "--memory-reservation=${toString (bytesOf requests.memory)}"
    ++ lib.optional (limits ? cpu) "--cpus=${cpusOf limits.cpu}"
    ++ lib.optional (
      (args.runAsUser or null) != null
    ) "--user=${toString args.runAsUser}:${toString args.runAsUser}"
    ++ lib.concatMap (h: map (n: "--add-host=${n}:${h.ip}") h.hostnames) hostAliases;
  owner = args.runAsUser or null;
  responseHeaders = args.responseHeaders or { };
}
