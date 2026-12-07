# Machines and access

Who you are on the nodes, which machines make up the lab, and how they're kept up to date. All of these go in `vars.nix`.

<!-- Generated from modules/vars/options.nix (nix build .#options-doc): don't edit by hand. -->

- **`username`**: Your Linux user on every node.
  <br>*string*
- **`timezone`**: Every node's timezone (timedatectl list-timezones).
  <br>*time zone (Region/City like "Europe/Berlin", or UTC: timedatectl list-timezones lists them)*, default `"UTC"`
- **`clusterSshKey`**: The SSH public key that may log in to every node.
  <br>*string*
- **`profile`**: "cluster" (several machines) or "single" (everything on one machine: no Longhorn, MetalLB or Argo CD by default).
  <br>*one of "cluster", "single"*, default `"cluster"`

## `nodes`

The machines, each one a node: one machine with profile = "single", otherwise masters and workers. More in the [guide](../adding-nodes.md).

- **`nodes.<name>.address`**: A fixed IP (DHCP reservation): deploys and joins without mDNS. Needed with profile = "single".
  <br>*null or IPv4 address (like 192.168.1.10)*, default `null`
- **`nodes.<name>.clusterInit`**: On one master of several: the one that has the cluster, which the others join (default: the first master by hostname).
  <br>*boolean*, default `false`
- **`nodes.<name>.disk`**: The disk nixlab installs on (erased), e.g. /dev/nvme0n1.
  <br>*device path (like /dev/sda or /dev/nvme0n1: lsblk lists them)*
- **`nodes.<name>.encrypt`**: Encrypt the disk, unlocked by the TPM (docs: Encryption at Rest). Only at install.
  <br>*boolean*, default `false`
- **`nodes.<name>.hostname`**: The node's hostname: hosts/&lt;hostname&gt;/hardware-configuration.nix.
  <br>*string*
- **`nodes.<name>.master`**: Runs the control plane (k3s server and etcd). One master, or three for high availability.
  <br>*boolean*, default `false`
- **`nodes.<name>.system`**: The node's platform (aarch64-linux for a Raspberry Pi 4/5).
  <br>*one of "x86_64-linux", "aarch64-linux"*, default `"x86_64-linux"`
- **`nodes.<name>.tags`**: Colmena tags, for deploying to a group of nodes.
  <br>*list of string*, default `[ ]`
- **`nodes.<name>.wakeOnLan`**: Wake the node over the network after a power cut: its network card's interface and MAC address (docs: Power).
- **`nodes.<name>.wakeOnLan.interface`**: The network card's interface on the node (ip link lists them), set up to wake on a packet.
  <br>*string*
- **`nodes.<name>.wakeOnLan.mac`**: The network card's MAC address.
  <br>*MAC address (like aa:bb:cc:dd:ee:ff)*


## `diskEncryption`

How encrypted disks (nodes.&lt;name&gt;.encrypt) are unlocked (docs: Encryption at Rest). More in the [guide](../encryption.md).

- **`diskEncryption.remoteUnlock`**: SSH on port 2222 in the boot stage, to unlock by hand (nixlab unlock). false: at the console only.
  <br>*boolean*, default `true`
- **`diskEncryption.tpm`**: The TPM unlocks the disk at boot (when the machine boots as it did at install). false: always unlock by hand.
  <br>*boolean*, default `true`


## `k3s`

k3s tuning (docs: Configuration, k3s). More in the [guide](../configuration.md#k3s).

- **`k3s.deadNodeTolerationSeconds`**: How long pods stay on a node that stopped answering before they're started elsewhere (Kubernetes' default: 300).
  <br>*unsigned integer (like 300)*, default `60`
- **`k3s.leaderElection`**: Longer control-plane leader election, for masters on slow disks: { } for the longer defaults.
- **`k3s.leaderElection.leaseDuration`**: With k3s.leaderElection set (longer leader election for masters on slow disks; `{ }` takes these defaults): how long a leader's lease lasts (Kubernetes' default: 15s).
  <br>*string*, default `"60s"`
- **`k3s.leaderElection.renewDeadline`**: How long the leader keeps trying to renew it before it steps down (Kubernetes' default: 10s); shorter than leaseDuration.
  <br>*string*, default `"40s"`
- **`k3s.stableNodePasswords`**: Reinstalled workers rejoin with the same node password (new clusters only).
  <br>*boolean*, default `false`


## `autoUpgrade`

Upgrades of the nodes from gitRepository (docs: Updates). More in the [guide](../updates.md).

- **`autoUpgrade.allowReboot`**: nightly: a node whose upgrade changed its kernel or initrd reboots into it, inside rebootWindow. false: never; the node switches to the new system, and the new kernel runs from the next boot (yours).
  <br>*boolean*, default `true`
- **`autoUpgrade.drainMinutes`**: nightly, with Kubernetes: how long a node may take to move its pods elsewhere before a reboot; if they haven't left by then, it doesn't reboot (the new system starts at its next boot).
  <br>*positive integer, meaning &gt;0*, default `15`
- **`autoUpgrade.enable`**: Upgrade the nodes from main of gitRepository.
  <br>*boolean*, default `true`
- **`autoUpgrade.imageSwitch`**: nightly, with Kubernetes: a node whose pod waits for a catalog app's NixOS image (built when the node switches: a newly enabled or changed app) switches to main by itself within a few minutes, without waiting for the night or for the nodes before it (but not while the rollout is held). It switches to all of main, not only the image: other pushed changes reach that node then too. It never reboots for it: a new kernel waits for the nightly reboot.
  <br>*boolean*, default `true`
- **`autoUpgrade.mode`**: nightly: every node upgrades at night, one after another. continuous: every node deploys each new commit to main within a minute (comin), and stays on its last good system if a deploy fails.
  <br>*one of "nightly", "continuous"*, default `"nightly"`
- **`autoUpgrade.pollSeconds`**: continuous: how often each node checks main for a new commit.
  <br>*positive integer, meaning &gt;0*, default `60`
- **`autoUpgrade.rebootWindow`**: nightly, with allowReboot: when a node whose upgrade needs a reboot (a new kernel or initrd) may reboot, in the nodes' time zone (timezone); with Kubernetes it drains itself first, only then. Outside the window the node neither switches nor reboots: the new system is installed for its next boot. An upgrade that needs no reboot switches whenever it runs. Strictly between lower and upper (a run at exactly lower is outside); across midnight when lower is later than upper (23:00 to 02:00). Set one of them and the other keeps its default.
- **`autoUpgrade.rebootWindow.lower`**: The window's start (a reboot comes after it).
  <br>*time of day, HH:MM (00:00 to 23:59)*, default `"03:00"`
- **`autoUpgrade.rebootWindow.upper`**: The window's end (a reboot comes before it). Not the same as lower.
  <br>*time of day, HH:MM (00:00 to 23:59)*, default `"06:00"`
- **`autoUpgrade.spacingMinutes`**: nightly: each next node starts this much after the one before it (masters first, then by hostname): the n-th node at time + (n-1) × spacingMinutes. With Kubernetes, a node also waits for the ones before it to be done (waitMinutes).
  <br>*unsigned integer, meaning &gt;=0*, default `15`
- **`autoUpgrade.staggerSeconds`**: continuous: each node deploys a new commit this much after the one before it, masters first (the nightly upgrade's order). 0: all at once.
  <br>*unsigned integer, meaning &gt;=0*, default `60`
- **`autoUpgrade.time`**: nightly: when the first node (a master) starts its upgrade, in the nodes' time zone (timezone).
  <br>*time of day, HH:MM (00:00 to 23:59)*, default `"03:30"`
- **`autoUpgrade.waitMinutes`**: nightly, with Kubernetes: how long a node waits for the nodes before it to finish upgrading and be Ready again; after that it skips the night.
  <br>*positive integer, meaning &gt;0*, default `120`


## `binaryCache`

A binary cache the nodes download their upgrades from, instead of building them (docs: Updates).

- **`binaryCache.publicKey`**: The cache's signing key: nodes only trust what it signed.
  <br>*string*, default `""`
- **`binaryCache.url`**: The cache's URL (empty: off). CI can push the nodes' builds there (CACHIX_NODE_CACHE).
  <br>*string*, default `""`


