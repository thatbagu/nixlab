# NixOS VM test of the tunnel to a VPS (tunnel.enable), for a lab behind
# CGNAT: the lab (tmaster: no Kubernetes, a native app behind Caddy with its
# internal CA) connects out to the VPS (nixlab.nixosModules.tunnel-server),
# and a device outside reaches the app at the VPS's address, with the lab's
# own certificate (TLS passes through the tunnel). Machines are numbered by
# name: outside .1, tmaster .2, vps .3.
{
  pkgs,
  mkVmLab,
  testLib,
  vmNode,
  nativeSingle,
  soloMaster,
  whoamiNative,
}:

let
  whoamiImage = (import ./images.nix { inherit pkgs; }).vm-native-app.whoami;
  lab = mkVmLab {
    overrides = nativeSingle // {
      tunnel = {
        enable = true;
        server = "192.168.1.3:2333";
      };
    };
    replace.nodes.tmaster = soloMaster "192.168.1.2";
    extraAppModules = [
      # For the internet, through the tunnel (which can't tell it from the
      # LAN: lan apps are refused with it).
      (whoamiNative { exposure = "public"; })
    ];
  };
  host = "whoami.yourdomain.example.com";
  rootCa = "/var/lib/caddy/.local/share/caddy/pki/authorities/local/root.crt";
in
testLib.mkVmTest {
  name = "nixlab-tunnel";
  nodeName = "tmaster";
  specialArgs = lab.specialArgsFor "tmaster";
  node = {
    imports = [ (vmNode lab "tmaster" { }) ];
    virtualisation.oci-containers.containers.whoami.imageFile = whoamiImage;
  };
  extraNodes = {
    vps = {
      imports = [ ../../modules/nixos/extras/tunnel/server.nix ];
      services.nixlab-tunnel-server = {
        enable = true;
        # The test token, as in secrets/k8s/tunnel/tunnel.yaml.
        tokenFile = "${pkgs.writeText "tunnel-token" "test-tunnel-token"}";
      };
    };
    outside.environment.systemPackages = [ pkgs.curl ];
  };

  testScript = ''
    # A file from one machine to another (root-only).
    def copy(path, frm, to, dest):
        content = frm.succeed(f"cat {path}").strip()
        to.succeed(f"install -D -m 0400 /dev/stdin {dest} <<'NIXLAB_EOF'\n{content}\nNIXLAB_EOF")

    start_all()
    try:
        with subtest("a device outside reaches the app through the VPS"):
            vps.wait_for_unit("rathole.service", timeout=300)
            tmaster.wait_for_unit("rathole.service", timeout=300)
            tmaster.wait_for_unit("caddy.service", timeout=300)
            tmaster.wait_for_unit("podman-whoami.service", timeout=300)
            tmaster.wait_until_succeeds("test -s ${rootCa}", timeout=120)
            copy("${rootCa}", tmaster, outside, "/tmp/ca.crt")
            # the app, at the VPS's address, with the lab's certificate
            outside.wait_until_succeeds("curl -sS --max-time 10 --cacert /tmp/ca.crt --resolve ${host}:443:192.168.1.3 https://${host}/ | grep -c '^Hostname:' >/dev/null", timeout=180)
    except Exception:
        # What went wrong, from the machines that are up (execute() would
        # boot one that isn't).
        for m, cmd in [
            (tmaster, "journalctl -u rathole --no-pager | tail -20"),
            (vps, "journalctl -u rathole -u nixlab-tunnel-credentials --no-pager | tail -30"),
        ]:
            if m.booted:
                print(f"--- {m.name}: {cmd}")
                print(m.execute(cmd)[1])
        raise
  '';
}
