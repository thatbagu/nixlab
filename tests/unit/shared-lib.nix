# lib/oci.nix: a NixOS service as a container image.
{
  expect,
  is,
  lib,
  pkgs,
}:

{
  # lib/oci.nix, from the shared library (lib/default.nix).
  shared-lib =
    let
      o = (import ../../lib { inherit lib; }).oci;
    in
    expect "shared-lib" [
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
