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
  ];
}
