# lib/native-state.nix: where a NixOS-module app keeps its state, on made-up
# services.
{
  expect,
  is,
  lib,
}:

let
  ns = import ../../lib/cluster/native-state.nix { inherit lib; };
  services = {
    # StateDirectory= as one string naming two directories.
    web = {
      serviceConfig = {
        DynamicUser = true;
        StateDirectory = "web web-cache";
      };
    };
    # As a list.
    worker = {
      serviceConfig = {
        DynamicUser = true;
        StateDirectory = [ "worker" ];
      };
    };
    plain.serviceConfig.StateDirectory = "plain";
  };
  # Two units' worth of state, like an app with its own database: "web"'s
  # (above), a second unit with its own StateDirectory=, a third only
  # ReadWritePaths= (a single string, and a list) and a fourth only
  # WorkingDirectory=; a fifth has no declarative confinement at all (a
  # database managing its own directory itself), findable only through
  # handoverUnits.
  multiServices = services // {
    db = {
      serviceConfig.StateDirectory = "db";
    };
    rw-one = {
      serviceConfig.ReadWritePaths = "/var/lib/rw-dir";
    };
    rw-many = {
      serviceConfig.ReadWritePaths = [
        "/var/lib/other"
        "/var/lib/rw-dir-2"
      ];
    };
    workdir = {
      serviceConfig.WorkingDirectory = "/var/lib/work-dir";
    };
    db-setup.serviceConfig = { };
  };
in
{
  lib-native-state = expect "lib-native-state" [
    (is (
      ns.dynamicStateDirs services == [
        "web"
        "web-cache"
        "worker"
      ]
    ) "dynamicStateDirs: a string's directories split on spaces, a list's kept, only DynamicUser's")
    (is (
      ns.persisted (ns.dynamicStateDirs services) "/var/lib/web-cache" == "/var/lib/private/web-cache"
      && ns.persisted (ns.dynamicStateDirs services) "/var/lib/plain" == "/var/lib/plain"
    ) "persisted: a DynamicUser directory under /var/lib/private, another where it is")
    (is (
      ns.unitOf {
        name = "app";
        state = [ "/var/lib/web-cache" ];
        inherit services;
      } == "web.service"
    ) "unitOf: the service with the state, its StateDirectory= split like dynamicStateDirs's")
    (is (
      ns.handoverUnitsOf {
        name = "app";
        state = [
          "/var/lib/web-cache"
          "/var/lib/db"
        ];
        services = multiServices;
        unit = "web";
      } == [
        "web.service"
        "db.service"
      ]
    ) "handoverUnitsOf: every unit owning any of its state paths, not only the one unitOf names")
    (is
      (
        ns.handoverUnitsOf {
          name = "app";
          state = [ "/var/lib/rw-dir" ];
          services = multiServices;
          unit = "web";
        } == [
          "web.service"
          "rw-one.service"
        ]
      )
      "handoverUnitsOf: a unit found through ReadWritePaths= (a single string), not only StateDirectory="
    )
    (is (
      ns.handoverUnitsOf {
        name = "app";
        state = [ "/var/lib/rw-dir-2" ];
        services = multiServices;
        unit = "web";
      } == [
        "web.service"
        "rw-many.service"
      ]
    ) "handoverUnitsOf: a unit found through ReadWritePaths= (a list), its other paths left out")
    (is (
      ns.handoverUnitsOf {
        name = "app";
        state = [ "/var/lib/work-dir" ];
        services = multiServices;
        unit = "web";
      } == [
        "web.service"
        "workdir.service"
      ]
    ) "handoverUnitsOf: a unit found through WorkingDirectory=")
    (is
      (
        ns.handoverUnitsOf {
          name = "app";
          state = [
            "/var/lib/web-cache"
            "/var/lib/db-own-dir"
          ];
          services = multiServices;
          unit = "web";
          handoverUnits = [ "db-setup" ];
        } == [
          "web.service"
          "db-setup.service"
        ]
      )
      "handoverUnitsOf: handoverUnits gates a unit with no declarative confinement of its own, the derivation can't find"
    )
    (is (
      ns.handoverUnitsOf {
        name = "app";
        state = [ "/var/lib/web-cache" ];
        services = multiServices;
        unit = "web";
        handoverUnits = [ "web" ];
      } == [ "web.service" ]
    ) "handoverUnitsOf: no duplicate when handoverUnits names the unit unitOf already found")
  ];
}
