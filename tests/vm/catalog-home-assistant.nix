# NixOS VM test of the catalog's Home Assistant, natively: it comes up
# through the gateway over HTTPS, its onboarding API answers (nothing in
# it is driven: catalog/home-assistant.nix leaves its setup to the user),
# and both survive a restart.
#
# tests/generate/catalog.nix's own generic VM test also covers this entry
# (catalog/home-assistant.nix, tests.isolated: found testing it packed
# into a bucket with other entries, its own startup, a sizeable Python
# import and its frontend assets, contended for the VM's cores badly
# enough that a neighbour's own health check timed out, long before
# either was actually unhealthy, so it always gets a bucket of its own
# now), up through the gateway and again after a restart, both natively
# and across a runtime switch; this file adds its onboarding API, which
# the generic one never checks for any entry.
{
  pkgs,
  mkVmLab,
  mkVmTest,
  vmNode,
  nativeSingle,
  soloMaster,
}:

let
  lab = mkVmLab {
    overrides = nativeSingle // {
      apps.home-assistant.enable = true;
    };
    replace.nodes.tmaster = soloMaster "192.168.1.1";
  };
  native = lab.nixidyEnv.config.nixlab.nativeApps;
  inherit (native.home-assistant) host;
  rootCa = "/var/lib/caddy/.local/share/caddy/pki/authorities/local/root.crt";
  base = "https://${host}";
  curl = "curl -s --max-time 10 --cacert ${rootCa} --resolve ${host}:443:127.0.0.1";
  health = "[[ $(${curl} -o /dev/null -w '%{http_code}' ${base}/manifest.json) =~ ^[23] ]]";
in
mkVmTest {
  name = "nixlab-catalog-home-assistant";
  inherit lab;
  node = {
    imports = [
      (vmNode lab "tmaster" {
        memory = 4096;
        cores = 2;
        diskSize = 8192;
        persist = 4096;
      })
    ];
    environment.systemPackages = [
      pkgs.curl
      pkgs.jq
    ];
  };

  subtests = [
    {
      name = "Home Assistant comes up, through the gateway";
      steps = [
        {
          waitForUnit = "multi-user.target";
          timeout = 900;
        }
        {
          waitForUnit = "caddy.service";
          timeout = 300;
        }
        {
          desc = "Caddy made its internal CA";
          waitUntil = "test -s ${rootCa}";
          timeout = 120;
        }
        {
          waitForUnit = "home-assistant.service";
          timeout = 900;
        }
        {
          desc = "it answers at ${base}/manifest.json";
          waitUntil = health;
          timeout = 600;
        }
        {
          desc = "its onboarding API answers, not yet done";
          succeed = ''
            ${curl} ${base}/api/onboarding | jq -e '[.[] | select(.step == "user")][0].done == false'
          '';
          timeout = 120;
        }
      ];
    }
    {
      name = "and again after a restart";
      steps = [
        { succeed = "systemctl restart home-assistant.service"; }
        {
          desc = "it answers again";
          waitUntil = health;
          timeout = 300;
        }
        {
          desc = "its onboarding API still answers";
          succeed = "${curl} ${base}/api/onboarding | jq -e 'length > 0' ";
        }
      ];
    }
  ];

  onFailure = [
    "systemctl status home-assistant --no-pager | tail -20"
    "journalctl -u home-assistant --no-pager | tail -60"
  ];
}
