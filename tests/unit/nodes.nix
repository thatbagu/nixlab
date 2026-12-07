# What nodes can be and run besides the cluster: a NAS, encrypted disks, a UPS,
# Tailscale, and names other than their hostnames.
{
  baseVars,
  expect,
  is,
  labs,
  lib,
  master,
  mkTestLab,
  renamedNodes,
}:

{
  # The NAS (ZFS pool, Samba and NFS shares) on its node.
  nas = expect "nas" [
    (is (!(master labs.default).services.samba.enable) "no NAS by default")
    (is (
      let
        c = master labs.nas;
      in
      c.boot.supportedFilesystems.zfs
      && builtins.match "[0-9a-f]{8}" c.networking.hostId != null
      && c.boot.zfs.extraPools == [ "tank" ]
      && lib.hasInfix "raidz1 /dev/sdb /dev/sdc /dev/sdd" c.systemd.services.nixlab-nas-pool.script
    ) "NAS: a ZFS raidz1 pool on its node, imported at boot, with a stable hostId")
    (is (lib.hasInfix "isn't empty" (master labs.nas).systemd.services.nixlab-nas-pool.script) "NAS: disks with data on them are refused")
    (is (
      let
        m = (master labs.nas).services.samba.settings.media;
      in
      m."valid users" == "alice bob"
      && m."write list" == "alice"
      && m."read only" == "yes"
      && m."vfs objects" == "shadow_copy2"
    ) "NAS: per-share users (read/write and read-only), snapshots as previous versions")
    (is (
      let
        c = master labs.nas;
      in
      lib.hasInfix "/tank/media 192.168.1.0/24(rw" c.services.nfs.server.exports
      && !lib.hasInfix "/tank/private" c.services.nfs.server.exports
    ) "NAS: only the shares marked nfs are exported, to the LAN")
    (is (
      let
        c = master labs.nas;
      in
      c.services.samba.settings.global."hosts allow" == "192.168.1.0/24 127.0.0.1"
      && lib.hasInfix "ip saddr 192.168.1.0/24 tcp dport { 139, 445, 2049, 5357 } accept" c.networking.firewall.extraInputRules
      && !c.services.samba.openFirewall
    ) "NAS: shares answer the LAN only")
    (is (
      (master labs.nas).sops.secrets ? nas_password_alice
      && (master labs.nas).services.sanoid.datasets.tank.daily == 30
    ) "NAS: passwords from SOPS, daily snapshots kept 30 days")
    (is (!labs.nas.nixosConfigurations.tworker.config.services.samba.enable) "NAS: only on its node")
  ];

  # Encrypted disks: LUKS, the TPM, remote unlock.
  encryption = expect "encryption" [
    (is (
      (master labs.default).disko.devices.disk.main.content.partitions.root.content.type == "lvm_pv"
    ) "disks aren't encrypted by default")
    (is (
      let
        root = (master labs.encrypted).disko.devices.disk.main.content.partitions.root.content;
      in
      root.type == "luks" && root.passwordFile == "/tmp/disk.key" && root.content.type == "lvm_pv"
    ) "encrypted: LUKS under the LVM volume, formatted with the install-time passphrase")
    (is (lib.elem "tpm2-device=auto" (master labs.encrypted).boot.initrd.luks.devices.crypted.crypttabExtraOpts) "encrypted: the TPM unlocks it at boot")
    (is (
      let
        inherit ((master labs.encrypted).boot.initrd.network) ssh;
      in
      ssh.enable
      && ssh.port == 2222
      && ssh.authorizedKeys == [ baseVars.clusterSshKey ]
      && ssh.hostKeys == [ "/persist/etc/secrets/initrd/ssh_host_ed25519_key" ]
      &&
        (master labs.encrypted).boot.initrd.systemd.users.root.shell
        == "/bin/systemd-tty-ask-password-agent"
    ) "encrypted: remote unlock over SSH (port 2222, your cluster key) asks for the passphrase")
    (is
      (
        ((master labs.encrypted).boot.initrd.systemd.network.networks."10-lan".dhcpV4Config.ClientIdentifier
          or null
        ) == "mac"
      )
      "encrypted: the boot stage asks DHCP by MAC, so it gets the node's usual address (for remote unlock)"
    )
    (is (
      labs.encrypted.nixosConfigurations.tworker.config.disko.devices.disk.main.content.partitions.root.content.type
      == "lvm_pv"
    ) "encrypted: only the nodes that ask for it")
    (is (
      let
        c = master labs.encrypted-no-tpm;
      in
      c.boot.initrd.luks.devices.crypted.crypttabExtraOpts == [ ] && !c.boot.initrd.network.ssh.enable
    ) "encryption without TPM or remote unlock: asks at the console")
  ];

  # Power: the UPS, Wake-on-LAN and graceful shutdowns.
  power = expect "power" [
    (is (!(master labs.default).power.ups.enable) "no UPS by default")
    (is (
      let
        u = (master labs.power).power.ups;
      in
      u.mode == "netserver"
      && u.upsmon.monitor.ups.type == "primary"
      && u.users.nixlab.upsmon == "primary"
    ) "UPS: its node is the primary")
    (is (
      let
        u = labs.power.nixosConfigurations.tworker.config.power.ups;
      in
      u.mode == "netclient"
      &&
        u.upsmon.monitor.ups == u.upsmon.monitor.ups
        // {
          system = "ups@192.168.1.10";
          type = "secondary";
        }
    ) "UPS: the other nodes watch it as secondaries, at its address")
    (is (
      lib.hasInfix "ip saddr 192.168.1.0/24 tcp dport 3493 accept" (master labs.power)
      .networking.firewall.extraInputRules
      && !lib.hasInfix "3493" labs.power.nixosConfigurations.tworker.config.networking.firewall.extraInputRules
    ) "UPS: only its node opens NUT's port, to the LAN")
    (is (
      labs.power.nixosConfigurations.tworker.config.networking.interfaces.enp1s0.wakeOnLan.enable
      && lib.hasInfix "wakeonlan aa:bb:cc:dd:ee:ff" (master labs.power)
      .systemd.services.nixlab-wake-nodes.script
    ) "Wake-on-LAN: the card wakes, and the master wakes the node when it boots")
    (is (
      lib.any (r: lib.hasInfix "kubelet.conf.d/50-nixlab-graceful-shutdown.conf" r)
        (master labs.default).systemd.tmpfiles.rules
      && !lib.hasInfix "shutdown-grace" (master labs.default).services.k3s.extraFlags
      && (master labs.default).services.logind.settings.Login.InhibitDelayMaxSec == 90
    ) "every shutdown stops pods gracefully")
  ];

  # Tailscale: the master as a router to the LAN.
  tailscale = expect "tailscale" [
    (is (!(master labs.default).services.tailscale.enable) "Tailscale is off by default")
    (is (
      let
        ts = (master labs.tailscale).services.tailscale;
      in
      ts.enable
      && ts.useRoutingFeatures == "server"
      && ts.authKeyFile == (master labs.tailscale).sops.secrets.tailscale_auth_key.path
      && lib.elem "--advertise-routes=192.168.1.0/24" ts.extraUpFlags
      && lib.elem "--login-server=https://headscale.example.org" ts.extraUpFlags
    ) "Tailscale on: the master routes the LAN, with the SOPS auth key and your login server")
    (is (
      !labs.tailscale.nixosConfigurations.tworker.config.services.tailscale.enable
    ) "Tailscale on: workers aren't routers by default")
    (is (lib.elem "/var/lib/tailscale" (
      map (d: d.directory or d) (master labs.tailscale).environment.persistence."/persist".directories
    )) "Tailscale on: the node's identity survives reboots")
  ];

  # Nodes whose names differ from their hostnames.
  node-names = expect "node-names" [
    (is
      (
        let
          c = labs.renamed-node.nixosConfigurations.tmaster.config;
        in
        c.services.tailscale.enable
        && c.power.ups.mode == "netserver"
        && c.systemd.services ? nixlab-nas-pool
      )
      "a node named by its key (tmaster), not its hostname (mybox): Tailscale, the NAS and the UPS still land on it"
    )
    (is
      (
        let
          c = (mkTestLab renamedNodes).nixosConfigurations;
        in
        c.master.config.networking.hostName == "mymaster"
        && c.master.config.boot.initrd.luks.devices ? crypted
        && c.master.config.system.build.toplevel.drvPath != ""
        && c.worker1.config.system.build.toplevel.drvPath != ""
      )
      "nodes whose names differ from their hostnames (the template's example) build, encryption included"
    )
    (is (
      let
        nightly = (mkTestLab renamedNodes).nixosConfigurations.master.config;
        continuous =
          (mkTestLab (
            renamedNodes
            // {
              overrides.autoUpgrade.mode = "continuous";
            }
          )).nixosConfigurations.master.config;
      in
      lib.hasSuffix "#master" nightly.system.autoUpgrade.flake
      && continuous.services.comin.hostname == "master"
    ) "upgrades build the node's configuration by its name (master), not its hostname (mymaster)")
  ];
}
