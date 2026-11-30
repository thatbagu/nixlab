# The shared library (lib/): pure functions, on made-up settings.
{
  expect,
  is,
  lib,
  pkgs,
}:

{
  # The shared library (lib/): pure functions, on made-up settings.
  shared-lib =
    let
      n = (import ../../lib { inherit lib; }).nodes;
      p = (import ../../lib { inherit lib; }).priorities;
      o = (import ../../lib { inherit lib; }).oci;
      vars = {
        nodes = {
          b = {
            hostname = "beta";
            master = true;
            address = "192.168.1.2";
          };
          a = {
            hostname = "alpha";
            master = true;
          };
          c = {
            hostname = "gamma";
            master = true;
            clusterInit = true;
          };
          w = {
            hostname = "worker";
            master = false;
            address = "192.168.1.9";
          };
        };
      };
    in
    expect "shared-lib" [
      (is (
        map (x: x.hostname) (n.masters vars) == [
          "alpha"
          "beta"
          "gamma"
        ]
      ) "nodes.masters: the masters, by hostname")
      (is (
        (n.firstMaster vars).hostname == "alpha" && n.firstMaster { nodes = { }; } == null
      ) "nodes.firstMaster: the first by hostname, or null")
      (is (
        (n.primaryMaster vars).hostname == "gamma"
        && (n.primaryMaster { nodes = { inherit (vars.nodes) a b; }; }).hostname == "alpha"
      ) "nodes.primaryMaster: the clusterInit one, else the first by hostname")
      (is (
        (n.byRef vars "b").hostname == "beta"
        && (n.byRef vars "beta").hostname == "beta"
        && n.byRef vars "nope" == null
        && n.byRef vars null == null
      ) "nodes.byRef: by key or hostname, null if none")
      (is (
        n.sshAddress vars.nodes.b == "192.168.1.2" && n.sshAddress vars.nodes.a == "alpha.local"
      ) "nodes.sshAddress: the address, else mDNS")
      (is (
        n.addressFrom "beta" vars.nodes.b == "127.0.0.1"
        && n.addressFrom "alpha" vars.nodes.w == "192.168.1.9"
        && n.addressFrom "beta" vars.nodes.a == "alpha"
      ) "nodes.addressFrom: itself on localhost, another at its address, else its hostname")
      (is (
        let
          d = p.deepDefault {
            a.b = 1;
            c = [ 2 ];
          };
        in
        d.a.b._type == "override" && d.a.b.priority == 900 && d.c.priority == 900
      ) "priorities.deepDefault: each value at 900 (lists as a whole)")
      (is ((p.deepForce { x = "y"; }).x.priority == 50) "priorities.deepForce: each value at 50")
      (is (
        map o.seconds [
          "5m"
          "1h 30min"
          "300"
          "1h30m"
        ] == [
          300
          5400
          300
          null
        ]
      ) "oci.seconds: systemd time spans, null when not understood")
      (is (
        map o.calendar [
          "hourly"
          "*:0/15"
          "*-*-* *:00/10:00"
          "Mon 04:00"
        ] == [
          3600
          900
          600
          null
        ]
      ) "oci.calendar: the intervals services use, null otherwise")
      # A NixOS app's service graph: Nextcloud's (a database, its setup, a
      # setup after it, a timer, three users).
      (is
        (
          let
            g = o.graph {
              inherit pkgs;
              stateVersion = "26.05";
              nixos =
                { pkgs, ... }:
                {
                  services.nextcloud = {
                    enable = true;
                    package = pkgs.nextcloud32;
                    hostName = "nc.example.org";
                    config = {
                      adminpassFile = "/run/secrets/adminpass";
                      dbtype = "pgsql";
                    };
                    database.createLocally = true;
                    configureRedis = true;
                  };
                };
            };
            names = map (u: u.name) g.units;
            index = n: lib.lists.findFirstIndex (x: x == n) null names;
            before = a: b: index a < index b;
            cron = lib.findFirst (u: u.name == "nextcloud-cron") null g.units;
          in
          g.problems == [ ]
          && before "postgresql" "postgresql-setup"
          && before "postgresql-setup" "nextcloud-setup"
          && before "nextcloud-setup" "phpfpm-nextcloud"
          && cron.kind == "timer"
          && cron.timer.every == 300
          && lib.all (u: g.users ? ${u}) [
            "nextcloud"
            "nginx"
            "postgres"
          ]
          && lib.elem "nginx" g.groups.nextcloud.members
        )
        "oci.graph: every unit the app starts, after what it's ordered after (a target's members too), its timers, its users"
      )
    ];

}
