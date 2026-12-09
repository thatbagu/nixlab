# The status page behind one interface (modules/core/status): what Gatus
# monitors and how is computed once, and each runtime provides the
# interface. Parity: a lab rendered on Kubernetes and the same lab natively
# monitor the same apps, at the same hosts and health paths, with the same
# checks; only where each runtime reaches an app differs (its Service, or
# its node and port), and both lead to the same app; and the page looks the
# same (its groups, its order, its header), decided once for both.
{
  catalogKube,
  coreInputs,
  coreParity,
  expect,
  is,
  labs,
  lib,
  master,
  mkTestLab,
  twins,
  variants,
}:

let
  coreStatus = import ../../modules/core/status { inherit lib; };
  statusOf = lab: coreStatus.for (coreInputs lab);

  # The pairs, as for the lab's DNS (core-dns.nix): one lab natively and on
  # Kubernetes (kubernetes.enable flipped). The catalog's apps (Jellyfin,
  # Uptime Kuma, Vaultwarden VPN-only) and the status page, on one machine;
  # and two machines' native apps (one on the worker), with the status page
  # (native apps are monitored by Kubernetes' Gatus too, through their
  # Service).
  multi = twins variants.no-kubernetes-multi;
  pairs = {
    catalog = {
      native = labs.catalog;
      kube = catalogKube;
    };
    inherit multi;
  };

  # What each runtime's Gatus is given, read from the render: natively the
  # gateway's (the master in these labs), on Kubernetes the ConfigMap.
  nativeGatus = lab: (master lab).services.gatus;
  kubeObjects = lab: app: lab.nixidyEnv.config.applications.${app}.objects or [ ];
  kubeGatus =
    lab:
    builtins.fromJSON
      (lib.findFirst (o: o.kind == "ConfigMap") null (kubeObjects lab "status")).data."config.yaml";

  # The logical side of each monitor: which app, at which host and path, in
  # which group.
  logical =
    s:
    lib.sort (a: b: a.app < b.app) (
      map (e: {
        inherit (e)
          app
          host
          healthPath
          group
          ;
      }) s.endpoints
    );

  # How the page looks, as Gatus is given it: each monitor's name and group,
  # in order, and the header.
  looks = g: {
    endpoints = map (e: { inherit (e) name group; }) g.endpoints;
    inherit (g.ui) header;
  };

  # Each monitor's checks, by host, without where it goes.
  checksOf =
    s:
    lib.listToAttrs (
      map (
        e:
        lib.nameValuePair e.name (
          removeAttrs e [
            "url"
            "group"
          ]
        )
      ) s.gatus.endpoints
    );

  # Where a monitor's target leads. On Kubernetes, a Service of the app's
  # (in its application): the app's own pods, or a native app's node (its
  # EndpointSlice). Natively, the app's node and port (localhost on the
  # gateway's node).
  kubeLeadsTo =
    lab: e:
    let
      m = builtins.match "([^.]+)\\.([^.]+)\\.svc:([0-9]+)" e.target;
      svcName = lib.elemAt m 0;
      port = lib.toInt (lib.elemAt m 2);
      objects = kubeObjects lab e.app;
      svc = lib.findFirst (
        o: o.kind == "Service" && o.metadata.name == svcName && o.metadata.namespace == lib.elemAt m 1
      ) null objects;
      slice = lib.findFirst (
        o: o.kind == "EndpointSlice" && (o.metadata.labels."kubernetes.io/service-name" or null) == svcName
      ) null objects;
    in
    if m == null || svc == null || !(lib.any (p: p.port == port) svc.spec.ports) then
      null
    else if slice == null then
      {
        service = svcName;
      }
    else
      {
        node = "${lib.head (lib.head slice.endpoints).addresses}:${toString (lib.head slice.ports).port}";
      };
  nativeLeadsTo =
    lab: e:
    let
      a = lab.nixidyEnv.config.nixlab.nativeApps.${e.app};
      inherit (lab.vars._nixlab.derived.core) gateway;
      parts = lib.splitString ":" e.target;
      addr = lib.head parts;
      port = lib.last parts;
    in
    {
      node = "${if addr == "127.0.0.1" then gateway.address else addr}:${port}";
      onGateway = a.node == gateway.node;
      local = addr == "127.0.0.1";
      atItsPort = port == toString a.port;
    };

  parity =
    name:
    { native, kube }:
    let
      n = statusOf native;
      k = statusOf kube;
      kLeads = map (kubeLeadsTo kube) k.endpoints;
    in
    [
      (is (n.enable && k.enable) "${name}: the page runs on both sides")
      (is (logical n == logical k && n.endpoints != [ ])
        "${name}: the same apps are monitored, at the same hosts and health paths, natively and on Kubernetes"
      )
      (is (
        n.host == k.host && n.exposure == k.exposure && n.title == k.title
      ) "${name}: the page at the same host, with the same exposure and title")
      (is (
        checksOf n == checksOf k
      ) "${name}: the same checks (interval, conditions) for each app; only the target differs")
      (is
        (
          looks n.gatus == looks k.gatus
          && looks (nativeGatus native).settings == looks (kubeGatus kube)
          && (looks n.gatus).header == "Status"
          && lib.all (e: e.group == e.namespace) n.endpoints
          && map (e: e.host) n.endpoints == lib.sort lib.lessThan (map (e: e.host) n.endpoints)
        )
        "${name}: the page looks the same on both sides: grouped by namespace, by host, under \"Status\" (as each Gatus is given it)"
      )
      (is (lib.all (
        l: l != null
      ) kLeads) "${name}: on Kubernetes, every target is a Service of the app's, at one of its ports")
      (is
        (lib.all (
          e:
          let
            l = nativeLeadsTo native e;
          in
          l.local == l.onGateway && l.atItsPort
        ) n.endpoints)
        "${name}: natively, an app is checked at its port: on localhost on the gateway's node, elsewhere at its node's address"
      )
      (is (lib.all
        (
          e:
          let
            l = kubeLeadsTo kube e;
          in
          !(l ? node)
          || l.node == (nativeLeadsTo native (lib.findFirst (x: x.app == e.app) null n.endpoints)).node
        )
        k.endpoints
      ) "${name}: a native app's Service on Kubernetes leads to the node and port the native page checks")
      # What each Gatus is actually given.
      (is (
        (nativeGatus native).enable && (nativeGatus native).settings.endpoints == n.gatus.endpoints
      ) "${name}: native Gatus monitors the shared endpoints, in order")
      (is (
        (kubeGatus kube).endpoints == k.gatus.endpoints
      ) "${name}: Kubernetes' Gatus monitors the shared endpoints, in order")
    ];
in
{
  core-status = expect "core-status" (
    coreParity {
      core = coreStatus;
      what = "status page";
      dir = "status";
      of = statusOf;
      kube = labs.status-page;
      native = labs.catalog;
    }
    ++ [
      (is (
        !(statusOf labs.default).enable && !(statusOf labs.no-kubernetes).enable
      ) "off by default, on both runtimes")

      # The interface's values for a few labs.
      (is
        (
          let
            s = statusOf labs.status-page;
            ep = h: lib.findFirst (e: e.host == h) null s.endpoints;
          in
          s.enable
          && s.host == "status.yourdomain.example.com"
          && s.exposure == "lan"
          && s.title == "yourdomain.example.com: status"
          &&
            s.gatus.ui == {
              title = "yourdomain.example.com: status";
              header = "Status";
            }
          &&
            s.gatus.web == {
              port = 8080;
            }
          &&
            ep "whoami.yourdomain.example.com" == {
              app = "whoami";
              host = "whoami.yourdomain.example.com";
              namespace = "myapp";
              group = "myapp";
              target = "whoami.myapp.svc:80";
              healthPath = "/";
              url = "http://whoami.myapp.svc:80/";
            }
          && (ep "checked.yourdomain.example.com").healthPath == "/health"
          && ep "status.yourdomain.example.com" == null
          && map (e: e.host) s.endpoints == lib.sort lib.lessThan (map (e: e.host) s.endpoints)
        )
        "status-page lab (Kubernetes): every route but the page's own, at its Service, grouped by namespace, by host"
      )
      (is (
        builtins.fromJSON
          (lib.findFirst (o: o.kind == "ConfigMap") null (kubeObjects labs.status-page "status"))
          .data."config.yaml" == (statusOf labs.status-page).gatus
      ) "Kubernetes: the ConfigMap is the shared Gatus settings")
      (is
        (
          let
            s = statusOf labs.catalog;
          in
          s.enable
          &&
            map (e: e.url) s.endpoints == [
              "http://127.0.0.1:8096/health"
              "http://127.0.0.1:3001/"
              "http://127.0.0.1:8222/alive"
            ]
          && lib.all (e: e.group == e.namespace) s.endpoints
          &&
            s.gatus.ui == {
              title = "home.arpa: status";
              header = "Status";
            }
          &&
            s.gatus.web == {
              address = "127.0.0.1";
              port = 8099;
            }
          && (master labs.catalog).services.gatus.settings.ui.title == s.title
          &&
            lib.hasInfix "reverse_proxy 127.0.0.1:8099"
              (master labs.catalog).services.caddy.virtualHosts."status.home.arpa".extraConfig
        )
        "catalog lab (native): the apps on the gateway's node at localhost, at their health paths, by host, grouped by namespace; Caddy serves the page from Gatus' address"
      )
      (is (
        map (e: e.target) (statusOf multi.native).endpoints == [
          "192.168.1.11:8081"
          "127.0.0.1:8080"
        ]
      ) "two machines (native): the worker's app at the worker's address")
      (
        let
          lab = mkTestLab (
            lib.recursiveUpdate variants.status-page {
              overrides.monitoring = {
                enable = true;
                flavor = "full";
              };
            }
          );
          hosts = map (e: e.host) (statusOf lab).endpoints;
          gw = lab.nixidyEnv.config.nixlab.gateway;
        in
        is
          (
            lib.elem "whoami.yourdomain.example.com" hosts
            && !(lib.elem "grafana.yourdomain.example.com" hosts)
            && !(lib.elem "pihole.home" hosts)
            && lib.elem "grafana.yourdomain.example.com" gw.hosts
            && !(lib.elem "pihole.home" gw.hosts)
          )
          "Kubernetes: the gateway's routes are the one list: the status page monitors the apps' (not Grafana's or Pi-hole's), the Gateway gets a listener for every HTTPS one (Grafana's, not Pi-hole's LAN names)"
      )
      (is
        (
          !(statusOf (
            mkTestLab (
              lib.recursiveUpdate variants.no-kubernetes-multi { overrides.statusPage.exposure = "none"; }
            )
          )).enable
          && (statusOf (
            mkTestLab (lib.recursiveUpdate variants.status-page { overrides.statusPage.exposure = "none"; })
          )).enable
        )
        "exposure = \"none\": natively no page (it's only served by the gateway), on Kubernetes Gatus runs without a route"
      )
    ]
    ++ lib.concatLists (lib.mapAttrsToList parity pairs)
  );
}
