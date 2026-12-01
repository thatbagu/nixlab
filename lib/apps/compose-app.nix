# An app from a Compose file (docker-compose.yml), as one nixlab.webApp:
# `service` is the app (its route, its port), the other services run next
# to it in the same pod and reach each other by their names, as in Compose
# (their names point at 127.0.0.1, so two services can't use one port).
# Named volumes become backed-up volumes; bind mounts, `build` and
# `env_file` aren't supported (each says what to do instead), nor are
# Compose keys nixlab can't carry over (privileged, network_mode, ...:
# `check` below lists what it reads and what it ignores).
#   { nixlab, ... }: nixlab.composeApp {
#     name = "paperless"; file = ./paperless/docker-compose.yml;
#     service = "webserver"; volumeSizes.data = "10Gi";
#   }
{
  lib,
  vars,
  common,
  nativeSettings,
  webApp,
}:

{
  name,
  file, # the Compose file
  service ? null, # the service the route goes to (default: the only one with ports)
  port ? null, # its port (default: the container side of its first ports entry)
  host ? "${name}.${vars.domain}",
  namespace ? name,
  volumeSizes ? { }, # { db = "5Gi"; }: per named volume (default 1Gi)
  runtime ? "kubernetes", # or "native": under Podman on `node`
  ...
}@args:
assert lib.assertMsg (lib.elem runtime [
  "kubernetes"
  "native"
]) "nixlab.composeApp ${name}: runtime is \"kubernetes\" or \"native\", not \"${runtime}\"";
assert lib.assertMsg (
  runtime == "kubernetes" || (args.node or null) != null
) "nixlab.composeApp ${name}: native apps need a node";
assert lib.assertMsg (
  runtime == "native" || (args.stateOn or "node") == "node"
) "nixlab.composeApp ${name}: stateOn = \"nas\" is for native apps (runtime = \"native\")";
assert lib.assertMsg (runtime == "kubernetes" || !(args.auth or false))
  "nixlab.composeApp ${name}: auth = true isn't available for native apps yet (the login runs in the Kubernetes gateway): keep the app on Kubernetes, or reach it over the VPN only";
assert lib.assertMsg
  (lib.all (k: !(args ? ${k})) [
    "image"
    "command"
    "args"
    "storage"
  ])
  "nixlab.composeApp ${name}: image, command and args come from the Compose file, and its volumes are its named volumes (volumeSizes): remove ${
    lib.concatStringsSep ", " (
      lib.filter (k: args ? ${k}) [
        "image"
        "command"
        "args"
        "storage"
      ]
    )
  }";
# A module (it needs pkgs to read the file), returned inside imports:
# app modules return attrsets.
{
  # (move-app refuses these: lib/build/apps-data.nix)
  nixlab.composeApps = [ name ];
  imports = [
    (
      { pkgs, ... }:
      let
        raw = lib.importJSON (
          pkgs.runCommand "compose-${name}.json" { nativeBuildInputs = [ pkgs.yq-go ]; } ''
            yq -o json . ${file} > $out
          ''
        );
        fail = msg: throw "nixlab.composeApp ${name}: ${msg}";

        # Variables, as Compose interpolates them in the file's values: from
        # the app's env, else the .env file next to the Compose file (there's
        # no shell environment at build time).
        dotEnvFile = if builtins.isPath file then dirOf file + "/.env" else null;
        dotEnv =
          if dotEnvFile != null && builtins.pathExists dotEnvFile then
            lib.listToAttrs (
              lib.concatMap (
                line:
                let
                  m = builtins.match "[ \t]*(export[ \t]+)?([A-Za-z_][A-Za-z0-9_]*)[ \t]*=[ \t]*(.*)" line;
                  v = lib.elemAt m 2;
                  quoted = builtins.match "(\"(.*)\"|'(.*)')[ \t]*" v;
                  # Unquoted: up to a " #" comment, without the spaces around.
                  bare = builtins.match "(.*[^ \t])?[ \t]*" (lib.head (builtins.split "[ \t]+#" v));
                in
                lib.optional (m != null) (
                  lib.nameValuePair (lib.elemAt m 1) (
                    if quoted != null then
                      (if lib.elemAt quoted 1 != null then lib.elemAt quoted 1 else lib.elemAt quoted 2)
                    else if lib.head bare == null then
                      ""
                    else
                      lib.head bare
                  )
                )
              ) (lib.splitString "\n" (builtins.readFile dotEnvFile))
            )
          else
            { };
        known = dotEnv // common.envValues (args.env or { });
        # "$$" is a "$"; $VAR and ${VAR} its value; ${VAR:-default} (unset or
        # empty) and ${VAR-default} (unset) a default; ${VAR:?message} and
        # ${VAR?message} refuse; ${VAR:+other} and ${VAR+other} the other
        # value when it's set. A variable without a value or default is
        # refused, not left empty.
        interpolate =
          s:
          let
            unset =
              v:
              "variable ${v} in \"${s}\" isn't set: nixlab reads the app's env and ${
                if dotEnvFile == null then "a .env file next to the Compose file" else toString dotEnvFile
              } (there's no shell environment): set it there, or give it a default (\${${v}:-value})";
            braced =
              e:
              let
                m = builtins.match "([A-Za-z_][A-Za-z0-9_]*)((:?)([-?+])(.*))?" e;
                v = lib.head m;
                colon = lib.elemAt m 2 == ":";
                op = lib.elemAt m 3;
                word = lib.elemAt m 4;
                set = known ? ${v} && !(colon && known.${v} == "");
              in
              if m == null then
                fail "\"${s}\": \${${e}} isn't a variable (write a literal $ as $$)"
              else if lib.hasInfix "\${" e then
                fail "\"${s}\": a variable inside another's default isn't supported"
              else if op == null then
                known.${v} or (fail (unset v))
              else if op == "-" then
                (if set then known.${v} else interpolate word)
              else if op == "?" then
                (if set then known.${v} else fail "\"${s}\": ${v} isn't set: ${word}")
              else if set then
                interpolate word
              else
                "";
          in
          lib.concatMapStrings (
            p:
            if lib.isString p then
              p
            else if lib.head p == null then
              fail "\"${s}\": a $ that isn't a variable: write a literal $ as $$"
            else if lib.head p == "$" then
              "$"
            else if lib.elemAt p 1 != null then
              braced (lib.elemAt p 1)
            else
              known.${lib.elemAt p 2} or (fail (unset (lib.elemAt p 2)))
          ) (builtins.split "\\$(\\$|\\{([^}]*)}|([A-Za-z_][A-Za-z0-9_]*))?" s);
        interpolated =
          v:
          if lib.isString v then
            interpolate v
          else if lib.isList v then
            map interpolated v
          else if lib.isAttrs v then
            lib.mapAttrs (_: interpolated) v
          else
            v;
        compose = interpolated raw;
        services =
          compose.services or (throw "nixlab.composeApp ${name}: ${toString file} has no services");

        withPorts = lib.attrNames (lib.filterAttrs (_: s: (s.ports or [ ]) != [ ]) services);
        main =
          if service != null then
            service
          else if lib.length withPorts == 1 then
            lib.head withPorts
          else
            fail "say which service is the app (service = \"...\"; services with ports: ${lib.concatStringsSep ", " withPorts})";
        mainService = services.${main} or (fail "no service ${main} in ${toString file}");

        # "8080:80", "80", "127.0.0.1:8080:80/tcp", { target = 80; }: the container's port.
        containerPort =
          p:
          if lib.isAttrs p then
            p.target
          else if lib.isInt p then
            p
          else
            lib.toInt (lib.head (lib.splitString "/" (lib.last (lib.splitString ":" p))));
        appPort =
          if port != null then
            port
          else if (mainService.ports or [ ]) != [ ] then
            containerPort (lib.head mainService.ports)
          else
            fail "service ${main} has no ports: set port";

        # Volumes: "name:/path[:ro]" or { type = "volume"; source; target;
        # read_only; }.
        parseVolume =
          svc: v:
          let
            long = lib.isAttrs v;
            parts = lib.splitString ":" v;
            source =
              if long then
                v.source or null
              else if lib.length parts >= 2 then
                lib.elemAt parts 0
              else
                null;
            target =
              if long then
                v.target
              else if lib.length parts >= 2 then
                lib.elemAt parts 1
              else
                v;
            isBind =
              source != null
              && (
                lib.hasPrefix "." source
                || lib.hasPrefix "/" source
                || lib.hasPrefix "~" source
                || (long && (v.type or "volume") == "bind")
              );
          in
          if source == null then
            fail "service ${svc}: anonymous volume ${target}: give it a name (name:${target})"
          else if isBind then
            fail "service ${svc}: bind mount ${source}:${target} isn't supported (data must live in a volume nixlab backs up): use a named volume"
          else
            {
              inherit source target;
              readOnly =
                if long then
                  v.read_only or false
                else
                  lib.length parts >= 3 && lib.elem "ro" (lib.splitString "," (lib.elemAt parts 2));
            };
        volumesOf = svc: map (parseVolume svc) (services.${svc}.volumes or [ ]);
        named = lib.unique (
          lib.concatMap (svc: map (v: v.source) (volumesOf svc)) (lib.attrNames services)
        );
        # Its claim, as webApp names it (a valid name as it is, any other,
        # e.g. "postgres_data", made into one: common.nix dnsLabel).
        claimOf = vol: common.dnsLabel "${name}-${vol}";
        # Natively, a volume as nixlab.nativeApps takes it.
        nativeVolumes =
          svc:
          map (v: { inherit (v) source target; } // lib.optionalAttrs v.readOnly { mode = "ro"; }) (
            volumesOf svc
          );

        # "FOO=bar", or "FOO" alone (and FOO: null), which Compose takes
        # from the shell: here from what interpolation knows (known), else
        # it's left unset (not set empty).
        envOf =
          svc:
          let
            e = services.${svc}.environment or { };
            pairs =
              if lib.isList e then
                lib.listToAttrs (
                  map (
                    kv:
                    let
                      p = lib.splitString "=" kv;
                    in
                    lib.nameValuePair (lib.head p) (
                      if lib.length p == 1 then null else lib.concatStringsSep "=" (lib.tail p)
                    )
                  ) e
                )
              else
                e;
          in
          common.envValues (lib.mapAttrs (n: v: if v == null then known.${n} or null else v) pairs);
        # A string command splits into words like a shell does: on spaces,
        # except inside '...' or "..." (as Compose does).
        words =
          c:
          if c == null then
            null
          else if lib.isList c then
            map toString c
          else
            let
              step =
                st: ch:
                if st.quote != null then
                  (if ch == st.quote then st // { quote = null; } else st // { cur = st.cur + ch; })
                else if ch == "\"" || ch == "'" then
                  st
                  // {
                    quote = ch;
                    started = true;
                  }
                else if ch == " " || ch == "\t" then
                  (
                    if st.started then
                      st
                      // {
                        words = st.words ++ [ st.cur ];
                        cur = "";
                        started = false;
                      }
                    else
                      st
                  )
                else
                  st
                  // {
                    cur = st.cur + ch;
                    started = true;
                  };
              end = lib.foldl' step {
                words = [ ];
                cur = "";
                quote = null;
                started = false;
              } (lib.stringToCharacters c);
            in
            if end.quote != null then
              fail "unterminated quote in command: ${c}"
            else
              end.words ++ lib.optional end.started end.cur;

        # The Compose keys nixlab carries over, and those it ignores (what
        # they do happens anyway, or doesn't matter here): any other key
        # is refused, not dropped.
        reads = [
          "image"
          "ports"
          "volumes"
          "environment"
          "entrypoint"
          "command"
          "user"
          "working_dir"
          "cap_add"
          "cap_drop"
          "extra_hosts"
          "tmpfs"
          "devices"
        ];
        ignored = [
          "build" # with an image: the image
          "depends_on" # every service starts with the pod (natively: after the app)
          "healthcheck"
          "restart" # Kubernetes and systemd restart them anyway
          "container_name"
          "labels"
          "logging"
          "expose"
          "links" # the services reach each other by name anyway
          "networks" # the services share one network
        ];
        hints = {
          privileged = "nixlab doesn't run Compose services privileged: for a device, use devices";
          network_mode = "the services share the app's network";
          pid = "each service has its own process namespace";
          ipc = "each service has its own IPC namespace";
          secrets = "use secretEnv (nixlab's Secrets)";
          configs = "put the file in a named volume, or the setting in environment";
          security_opt = "the container runs with the runtime's default profile";
          sysctls = "set them on the node (overrides.nixos)";
          ulimits = "set them on the node (overrides.nixos)";
          volumes_from = "mount the same named volume";
          shm_size = "mount a tmpfs at /dev/shm";
        };
        check =
          svc:
          let
            s = services.${svc};
            unsupported = lib.filter (k: !(lib.elem k (reads ++ ignored)) && !(lib.hasPrefix "x-" k)) (
              lib.attrNames s
            );
          in
          if s ? build && !(s ? image) then
            fail "service ${svc} is built from source (build): nixlab needs an image, push it to a registry first"
          else if s ? env_file then
            fail "service ${svc}: env_file isn't supported: put the values in environment, and secrets in secretEnv"
          else if !(s ? image) then
            fail "service ${svc} has no image"
          else if unsupported != [ ] then
            fail "service ${svc}: ${
              lib.concatMapStringsSep "; " (
                k: "${k} isn't supported" + lib.optionalString (hints ? ${k}) " (${hints.${k}})"
              ) unsupported
            }. nixlab reads ${lib.concatStringsSep ", " reads}, and ignores ${lib.concatStringsSep ", " ignored}"
          else if svc != main && s ? devices then
            fail "service ${svc}: devices go to the app's own service (${main}) only"
          else
            builtins.deepSeq [
              (userOf svc)
              (devicesOf svc)
              (extraHostsOf svc)
              (tmpfsOf svc)
            ] true;

        # user: "1000" or "1000:1000" (numbers: Kubernetes takes no names).
        userOf =
          svc:
          let
            u = toString services.${svc}.user;
            m = builtins.match "([0-9]+)(:([0-9]+))?" u;
          in
          if !(services.${svc} ? user) then
            null
          else if m == null then
            fail "service ${svc}: user \"${u}\": give it as numbers (uid, or uid:gid), as Kubernetes needs"
          else
            {
              raw = u;
              uid = lib.toInt (lib.head m);
              gid = if lib.elemAt m 2 == null then null else lib.toInt (lib.elemAt m 2);
            };
        # devices: "/dev/ttyUSB0" or "/dev/ttyUSB0:/dev/ttyUSB0" (the same path).
        devicesOf =
          svc:
          map (
            d:
            let
              p = lib.splitString ":" d;
            in
            if !(lib.isString d) then
              fail "service ${svc}: devices: write each as \"/dev/x\" (or \"/dev/x:/dev/x\")"
            else if lib.length p > 1 && lib.elemAt p 0 != lib.elemAt p 1 then
              fail "service ${svc}: device ${d}: it's mounted at its own path (${lib.head p}), not another"
            else
              lib.head p
          ) (services.${svc}.devices or [ ]);
        # extra_hosts: [ "host:ip" "host=ip" ] or { host = ip; }.
        extraHostsOf =
          svc:
          let
            h = services.${svc}.extra_hosts or [ ];
          in
          if lib.isAttrs h then
            lib.mapAttrsToList (host: ip: {
              inherit host;
              ip = toString ip;
            }) h
          else
            map (
              e:
              let
                m = builtins.match "([^:=]+)[:=]\\[?([^]]*)]?" e;
              in
              if m == null then
                fail "service ${svc}: extra_hosts entry ${e}: write it as host:ip"
              else
                {
                  host = lib.head m;
                  ip = lib.elemAt m 1;
                }
            ) h;
        # tmpfs: "/run" or "/run:size=64m,mode=1777", one or a list.
        tmpfsOf =
          svc:
          lib.imap0 (
            i: t:
            let
              p = lib.splitString ":" t;
              opts = lib.listToAttrs (
                map (
                  o:
                  let
                    kv = lib.splitString "=" o;
                  in
                  lib.nameValuePair (lib.head kv) (lib.concatStringsSep "=" (lib.tail kv))
                ) (lib.filter (o: o != "") (lib.splitString "," (lib.concatStringsSep ":" (lib.tail p))))
              );
              size = builtins.match "([0-9]+)([bkmg]?)" (opts.size or "");
            in
            if !(lib.isString t) then
              fail "service ${svc}: tmpfs: write each as \"/path\" or \"/path:size=64m\""
            else if opts ? size && size == null then
              fail "service ${svc}: tmpfs ${t}: size is a number with b, k, m or g"
            else
              {
                raw = t;
                path = lib.head p;
                volume = common.dnsLabel "tmp-${svc}-${toString i}";
                # As a Kubernetes quantity.
                sizeLimit =
                  if size == null then
                    null
                  else
                    lib.head size
                    + {
                      "" = "";
                      b = "";
                      k = "Ki";
                      m = "Mi";
                      g = "Gi";
                    }
                    .${lib.elemAt size 1};
              }
          ) (lib.toList (services.${svc}.tmpfs or [ ]));
        capName = c: lib.removePrefix "CAP_" (lib.toUpper c);

        # On Kubernetes: the container fields a service's keys become
        # (its tmpfs mounts aside).
        k8sFields =
          svc:
          let
            s = services.${svc};
            u = userOf svc;
            securityContext =
              lib.optionalAttrs (u != null) (
                {
                  runAsUser = u.uid;
                }
                // lib.optionalAttrs (u.gid != null) { runAsGroup = u.gid; }
              )
              // lib.optionalAttrs (s ? cap_add || s ? cap_drop) {
                capabilities =
                  lib.optionalAttrs (s ? cap_add) { add = map capName s.cap_add; }
                  // lib.optionalAttrs (s ? cap_drop) { drop = map capName s.cap_drop; };
              };
          in
          lib.optionalAttrs (s ? working_dir) { workingDir = s.working_dir; }
          // lib.optionalAttrs (securityContext != { }) { inherit securityContext; };
        tmpfsMounts =
          svc:
          map (t: {
            name = t.volume;
            mountPath = t.path;
          }) (tmpfsOf svc);
        tmpfsVolumes = lib.concatMap (
          svc:
          map (t: {
            name = t.volume;
            emptyDir = {
              medium = "Memory";
            }
            // lib.optionalAttrs (t.sizeLimit != null) { inherit (t) sizeLimit; };
          }) (tmpfsOf svc)
        ) (lib.attrNames services);
        # Natively: the same keys as Podman options.
        podmanOptionsOf =
          svc:
          let
            s = services.${svc};
            u = userOf svc;
          in
          lib.optional (u != null) "--user=${u.raw}"
          ++ lib.optional (s ? working_dir) "--workdir=${s.working_dir}"
          ++ map (c: "--cap-add=${capName c}") (s.cap_add or [ ])
          ++ map (c: "--cap-drop=${capName c}") (s.cap_drop or [ ])
          ++ map (t: "--tmpfs=${t.raw}") (tmpfsOf svc);
        # Every service's extra_hosts (one network: the pod's, or the app
        # container's, which the others join).
        extraHosts = lib.concatMap extraHostsOf (lib.attrNames services);

        sidecar =
          svc:
          let
            s = services.${svc};
          in
          assert check svc;
          {
            name = common.dnsLabel svc;
            inherit (s) image;
            env = lib.mapAttrsToList (n: v: {
              name = n;
              value = v;
            }) (envOf svc);
            volumeMounts = map volumeMount (volumesOf svc) ++ tmpfsMounts svc;
          }
          // lib.optionalAttrs (s ? entrypoint) { command = words s.entrypoint; }
          // lib.optionalAttrs (s ? command) { args = words s.command; }
          # (webApp's allowPrivilegeEscalation = false is replaced by a
          # sidecar's own securityContext: kept here.)
          // lib.recursiveUpdate { securityContext.allowPrivilegeEscalation = false; } (k8sFields svc);

        volumeMount =
          v:
          {
            name = claimOf v.source;
            mountPath = v.target;
          }
          // lib.optionalAttrs v.readOnly { readOnly = true; };

        others = lib.filter (svc: svc != main) (lib.attrNames services);
        mainVolumes = volumesOf main;

        # A service's user owns nothing on a new volume (its root is root's):
        # the pod's fsGroup gives the volumes to its group (every container
        # in the pod is in it), the app's service's first, else another's
        # that mounts one.
        fsGroup =
          let
            users = lib.filter (svc: userOf svc != null && volumesOf svc != [ ]) ([ main ] ++ others);
            u = userOf (lib.head users);
          in
          if users == [ ] then
            null
          else if u.gid != null then
            u.gid
          else
            u.uid;
        # The services' names in the pod's /etc/hosts: Kubernetes takes DNS
        # names only (lowercase; "db_1" can't be one: it's reached by its
        # address, 127.0.0.1, instead).
        aliases = lib.filter (
          n:
          builtins.match "[a-z0-9]([-a-z0-9]*[a-z0-9])?(\\.[a-z0-9]([-a-z0-9]*[a-z0-9])?)*" n != null
          || lib.warn "nixlab.composeApp ${name}: service ${n} can't be reached by its name on Kubernetes (a host name has lowercase letters, digits, '-' and '.' only): rename it, or reach it at 127.0.0.1" false
        ) (map lib.toLower (lib.attrNames services));

        # Natively: the entrypoint and arguments as one command, or the
        # arguments alone (the image's entrypoint stays).
        nativeCommand =
          svc:
          let
            s = services.${svc};
          in
          if s ? entrypoint then
            words s.entrypoint ++ (if s ? command then words s.command else [ ])
          else
            null;
        nativeArgs =
          svc:
          let
            s = services.${svc};
          in
          if !(s ? entrypoint) && s ? command then words s.command else null;
        # Natively, the node's side of the first ports entry ("8080:80" ->
        # 8080; "80" -> the container's port): where the gateway reaches it.
        hostPort =
          let
            p = lib.head (mainService.ports or [ appPort ]);
          in
          if lib.isString p && lib.length (lib.splitString ":" p) >= 2 then
            lib.toInt (lib.elemAt (lib.reverseList (lib.splitString ":" p)) 1)
          else if lib.isAttrs p && p ? published then
            lib.toInt (toString p.published)
          else
            appPort;
        extra = nativeSettings {
          who = "nixlab.composeApp ${name}";
          inherit args;
          own = [
            "name"
            "file"
            "service"
            "port"
            "host"
            "namespace"
            "volumeSizes"
            "runtime"
            "node"
            "stateOn"
            "env"
            "secretEnv"
            "secrets"
            "syncWave"
            "exposure"
            "vpnGroups"
            "healthcheck"
            "devices"
          ];
        };
        native = {
          nixlab.nativeApps.${name} = {
            inherit name namespace host;
            inherit (args) node;
            inherit (extra) responseHeaders;
            podmanOptions =
              extra.podmanOptions ++ podmanOptionsOf main ++ map (h: "--add-host=${h.host}:${h.ip}") extraHosts;
            devices = devicesOf main ++ args.devices or [ ];
            port = if port != null then port else hostPort;
            containerPort = appPort;
            inherit (mainService) image;
            command = nativeCommand main;
            args = nativeArgs main;
            env = envOf main // common.envValues (args.env or { });
            secretEnv = args.secretEnv or { };
            volumes = nativeVolumes main;
            sidecars = lib.genAttrs others (
              svc:
              assert check svc;
              {
                inherit (services.${svc}) image;
                env = envOf svc;
                command = nativeCommand svc;
                args = nativeArgs svc;
                volumes = nativeVolumes svc;
                podmanOptions = podmanOptionsOf svc;
              }
            );
            hostAliases = lib.attrNames services;
            exposure = vars.exposure.of host (args.exposure or null);
            vpnGroups = args.vpnGroups or null;
            # Its data (the named volumes) on the node, or on the NAS.
            stateOn = args.stateOn or "node";
          }
          // lib.optionalAttrs (args ? syncWave) { inherit (args) syncWave; };
          nixlab.appSecrets = lib.mapAttrs (_: keys: { inherit namespace keys; }) (args.secrets or { });
          nixlab.healthchecks = lib.optionalAttrs (args ? healthcheck) { ${name} = args.healthcheck; };
        };
      in
      assert check main;
      # Natively, check every service's volumes now (the render itself only
      # needs the route), so a bind mount is refused as on Kubernetes.
      if runtime == "native" then
        builtins.deepSeq (map volumesOf (lib.attrNames services)) (
          assert lib.assertMsg (extra.errors == [ ]) (lib.concatStringsSep "\n" extra.errors);
          native
        )
      else
        webApp (
          removeAttrs args [
            "file"
            "service"
            "volumeSizes"
            "runtime"
            "stateOn"
          ]
          // {
            inherit name namespace host;
            inherit (mainService) image;
            port = appPort;
            env = envOf main // (args.env or { });
            # Each named volume is a claim ("<name>-<volume>"), mounted where each
            # service has it (services may share one).
            claims = lib.genAttrs named (vol: volumeSizes.${vol} or "1Gi") // args.claims or { };
            mounts =
              lib.listToAttrs (
                map (v: lib.nameValuePair v.target v.source) (lib.filter (v: !v.readOnly) mainVolumes)
              )
              // args.mounts or { };
            sidecars = map sidecar others ++ args.sidecars or [ ];
            hostAliases = [
              {
                ip = "127.0.0.1";
                hostnames = aliases;
              }
            ]
            ++ map (h: {
              inherit (h) ip;
              hostnames = [ h.host ];
            }) extraHosts
            ++ args.hostAliases or [ ];
            devices = devicesOf main ++ args.devices or [ ];
            extraVolumes = tmpfsVolumes ++ args.extraVolumes or [ ];
            # (Read-only volumes: mounts has no read-only ones.)
            extraMounts =
              map volumeMount (lib.filter (v: v.readOnly) mainVolumes)
              ++ tmpfsMounts main
              ++ args.extraMounts or [ ];
            container = lib.recursiveUpdate (k8sFields main) (args.container or { });
            pod = lib.recursiveUpdate (lib.optionalAttrs (fsGroup != null) {
              securityContext = {
                inherit fsGroup;
                # (Not every file on every start: when the volume's root
                # isn't the group's yet.)
                fsGroupChangePolicy = "OnRootMismatch";
              };
            }) (args.pod or { });
          }
          // lib.optionalAttrs (mainService ? entrypoint) { command = words mainService.entrypoint; }
          // lib.optionalAttrs (mainService ? command) { args = words mainService.command; }
        )
    )
  ];
}
