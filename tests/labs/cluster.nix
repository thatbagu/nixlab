# Node topology: high availability, the master+worker pair, and the
# one-machine profile.
{
  mkNode,
  soloMaster,
  gatewayVmApp,
  allLayersOff,
}:

let
  # The master alone, at a fixed address (replace.nodes.tmaster).
  # One machine with the whole platform (profile = "single").
  singleNode = {
    overrides.profile = "single";
    replace.nodes.tmaster = soloMaster "192.168.1.50";
  };

  # Node names differ from hostnames, as in the template's example
  # (nodes.master.hostname = "mymaster").
  renamedNodes = {
    replace.nodes = {
      master = mkNode "mymaster" true {
        address = "192.168.1.10";
        encrypt = true;
      };
      worker1 = mkNode "worker1" false { address = "192.168.1.11"; };
    };
  };

  # Three masters with fixed addresses (the VM test network numbers machines
  # in name order: tmaster .1, tmaster2 .2, tmaster3 .3), and just k3s.
  haNode = name: n: mkNode name true { address = "192.168.1.${toString n}"; };
  haOverrides = allLayersOff // {
    nodes = {
      tmaster = haNode "tmaster" 1;
      tmaster2 = haNode "tmaster2" 2;
      tmaster3 = haNode "tmaster3" 3;
    };
  };

  # The master + worker VM test: real networking between two machines (the
  # test network numbers them in name order: tmaster .1, tworker .2), the
  # cluster's ports limited to the LAN.
  multinodeOverrides = allLayersOff // {
    nodes = {
      tmaster.address = "192.168.1.1";
      tworker.address = "192.168.1.2";
    };
    lan = {
      subnet = "192.168.1.0/24";
      restrictClusterPorts = true;
    };
  };

  # The single-node VM test: the platform on one machine (its address: the
  # test network numbers machines in name order, client .1, tmaster .2), with
  # a web app; no internet, so the internal CA.
  singleVm = {
    overrides = {
      profile = "single";
      cloudflare.enable = false;
    };
    replace.nodes.tmaster = soloMaster "192.168.1.2";
    extraAppModules = [ gatewayVmApp ];
  };

  variants = {
    # Three masters (high availability), fixed addresses.
    ha = {
      overrides = haOverrides;
    };
    multinode-vm.overrides = multinodeOverrides;
    # Everything on one machine (profile = "single").
    single = singleNode;
    single-vm = singleVm;
    # The same with Blocky as the lab's DNS (tests/vm/dns-blocky.nix).
    single-blocky-vm = singleVm // {
      overrides = singleVm.overrides // {
        dns.provider = "blocky";
      };
    };
    # The same with AdGuard Home as the lab's DNS (tests/vm/dns-adguard.nix).
    single-adguard-vm = singleVm // {
      overrides = singleVm.overrides // {
        dns.provider = "adguard";
      };
    };
    # The same with Technitium DNS Server as the lab's DNS
    # (tests/vm/dns-technitium.nix).
    single-technitium-vm = singleVm // {
      overrides = singleVm.overrides // {
        dns.provider = "technitium";
      };
    };
  };
in
{
  inherit
    singleNode
    renamedNodes
    haNode
    haOverrides
    multinodeOverrides
    singleVm
    variants
    ;
}
