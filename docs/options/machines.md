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

The machines, each one a node: one machine with profile = "single", otherwise masters and workers. More in the [guide](../adding-nodes.md), including settings not listed here.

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
  <br>*null or (open submodule of attribute set of anything)*, default `null`
- **`nodes.<name>.wakeOnLan.interface`**: The network card's interface on the node (ip link lists them), set up to wake on a packet.
  <br>*string*
- **`nodes.<name>.wakeOnLan.mac`**: The network card's MAC address.
  <br>*MAC address (like aa:bb:cc:dd:ee:ff)*


## `diskEncryption`

Disk encryption settings (docs: Encryption at Rest). More in the [guide](../encryption.md), including settings not listed here.



## `k3s`

k3s tuning (docs: Configuration, k3s). More in the [guide](../configuration.md#k3s), including settings not listed here.

- **`k3s.deadNodeTolerationSeconds`**: How long pods stay on a node that stopped answering before they're started elsewhere (Kubernetes' default: 300).
  <br>*unsigned integer (like 300)*, default `60`
- **`k3s.leaderElection.leaseDuration`**: With k3s.leaderElection set (longer leader election for masters on slow disks; `{ }` takes these defaults): how long a leader's lease lasts (Kubernetes' default: 15s).
  <br>*string*, default `"60s"`
- **`k3s.leaderElection.renewDeadline`**: How long the leader keeps trying to renew it before it steps down (Kubernetes' default: 10s); shorter than leaseDuration.
  <br>*string*, default `"40s"`
- **`k3s.stableNodePasswords`**: Reinstalled workers rejoin with the same node password (new clusters only).
  <br>*boolean*, default `false`


## `autoUpgrade`

Upgrades of the nodes from gitRepository (docs: Updates). More in the [guide](../updates.md), including settings not listed here.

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
- **`autoUpgrade.staggerSeconds`**: continuous: each node deploys a new commit this much after the one before it, masters first (the nightly upgrade's order). 0: all at once.
  <br>*unsigned integer, meaning &gt;=0*, default `60`
- **`autoUpgrade.waitMinutes`**: nightly, with Kubernetes: how long a node waits for the nodes before it to finish upgrading and be Ready again; after that it skips the night.
  <br>*positive integer, meaning &gt;0*, default `120`


## `binaryCache`

A binary cache the nodes download their upgrades from, instead of building them (docs: Updates).

- **`binaryCache.publicKey`**: The cache's signing key: nodes only trust what it signed.
  <br>*string*, default `""`
- **`binaryCache.url`**: The cache's URL (empty: off). CI can push the nodes' builds there (CACHIX_NODE_CACHE).
  <br>*string*, default `""`


