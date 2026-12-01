# NixOS VM test of a cold restore, the migration runbook: a lab backs an
# app's volume up to S3, then its machine is gone for good. A brand-new
# machine (tnew: an empty disk, the same repository and secrets, the old one's
# name and address) comes up as a fresh cluster, and nixlab-restore-all
# brings the app's data back from S3. Checks that the data written on the old
# machine is what the app has on the new one.
{
  pkgs,
  mkVmLab,
  testLib,
  vmNode,
  appBackupsVm,
}:

let
  inherit (pkgs) lib;
  images = import ./images.nix { inherit pkgs; };
  lab = mkVmLab appBackupsVm;
  k = "k3s kubectl";
  notes = "${k} -n notes exec deploy/notes --";

  # The lab's master; tnew is the same machine rebuilt from the repository.
  machine = {
    imports = [
      (vmNode lab "tmaster" {
        memory = 3072;
        cores = 2;
        diskSize = 8192;
        persist = 8192;
        images = builtins.attrValues images.vm-app-backups;
      })
    ];
    modules.k8s.stripImageDigests = true;
  };
in
testLib.mkVmTest {
  name = "nixlab-cold-restore";
  nodeName = "tmaster";
  specialArgs = lab.specialArgsFor "tmaster";
  node = machine;

  extraNodes = {
    # The S3 target, as in app-backups.nix (machines are numbered by name:
    # s3 .1, tmaster .2, tnew .3).
    s3 = {
      systemd.tmpfiles.rules = [ "d /srv/s3/homelab-backup 0755 root root -" ];
      systemd.services.s3 = {
        wantedBy = [ "multi-user.target" ];
        after = [ "network.target" ];
        serviceConfig.ExecStart = "${pkgs.rclone}/bin/rclone serve s3 --addr :9000 --auth-key volsync-test,volsync-test-secret /srv/s3";
      };
      networking.firewall.allowedTCPPorts = [ 9000 ];
    };
    # The replacement: the old machine's name and address, on an empty disk.
    tnew = {
      imports = [ machine ];
      networking.hostName = lib.mkForce "tmaster";
      networking.interfaces.eth1.ipv4.addresses = lib.mkForce [
        {
          address = "192.168.1.2";
          prefixLength = 24;
        }
      ];
    };
  };

  testScript = ''
    # A file from one machine to another (root-only).
    def copy(path, frm, to):
        content = frm.succeed(f"cat {path}").strip()
        to.succeed(f"install -D -m 0400 /dev/stdin {path} <<'NIXLAB_EOF'\n{content}\nNIXLAB_EOF")

    # tnew boots only once tmaster is gone.
    tmaster.start()
    s3.start()
    try:
        with subtest("the old machine backs the app's data up to S3"):
            s3.wait_for_unit("s3.service", timeout=300)
            tmaster.wait_for_unit("k3s.service", timeout=300)
            tmaster.wait_until_succeeds("${k} -n volsync-system rollout status deploy/volsync --timeout=10s", timeout=900)
            tmaster.wait_until_succeeds("${k} -n notes rollout status deploy/notes --timeout=10s", timeout=600)
            tmaster.wait_until_succeeds("${k} -n notes get replicationsource notes-data", timeout=300)
            tmaster.succeed("${notes} sh -c 'echo survives-a-rebuild > /data/hello'")
            tmaster.succeed("nixlab-backup-now notes/notes-data && date -u +%Y-%m-%dT%H:%M:%SZ > /tmp/as-of")
            s3.succeed("test -n \"$(ls -A /srv/s3/homelab-backup/apps/volsync/notes-notes-data/snapshots)\"")
            # the backup's time, kept off the machine that's about to go
            copy("/tmp/as-of", tmaster, s3)

        with subtest("the machine is gone; a new one from the repository restores it"):
            tmaster.shutdown()
            tnew.start()
            tnew.wait_for_unit("k3s.service", timeout=600)
            # a fresh cluster: the app starts with an empty volume
            tnew.wait_until_succeeds("${k} -n notes rollout status deploy/notes --timeout=10s", timeout=900)
            tnew.wait_until_succeeds("${k} -n volsync-system rollout status deploy/volsync --timeout=10s", timeout=900)
            copy("/tmp/as-of", s3, tnew)
            tnew.succeed("nixlab-restore-all --as-of $(cat /tmp/as-of) --yes")
            tnew.wait_until_succeeds("${k} -n notes rollout status deploy/notes --timeout=10s", timeout=600)
            # the data written on the old machine
            tnew.succeed("c=$(${notes} cat /data/hello); echo \"got: $c\" >&2; [ \"$c\" = survives-a-rebuild ]")
    except Exception:
        # What went wrong, from the machines that are up (execute() would
        # boot one that isn't).
        for m, cmd in [
            (tmaster, "${k} -n notes get replicationsource notes-data -o yaml | tail -40; ${k} -n notes get pods,jobs -o wide; ${k} -n notes logs -l app.kubernetes.io/created-by=volsync --tail=30 --prefix"),
            (tnew, "${k} -n notes get replicationsource,replicationdestination,pods,pvc -o wide; ${k} -n notes describe replicationdestination | tail -30"),
        ]:
            if m.booted:
                print(f"--- {m.name}: {cmd}")
                print(m.execute(cmd)[1])
        raise
  '';
}
