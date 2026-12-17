# The nodes' secrets for `nixlab secrets` (tools/secrets/secrets.nix): the top-level
# keys of secrets.yaml. Which ones exist comes from your config, never a list
# kept here: every sops.secrets entry a node declares whose file is the
# nodes' own (secrets.yaml, sops-nix's defaultSopsFile), read at run time with
#   nix eval --json .#nixosConfigurations --apply <apply>
# so a feature you turn on (ups, nas, tailscale, a module of yours in
# extraNixosModules) shows up by itself. Entries that point into secrets/k8s/
# are the cluster's Secrets, which the rest of the tool already handles.
# What's here only says how a kind is made (generated, hashed, ...) and what
# to say about it.
{ lib, vars }:

let
  # Encrypted nodes: the tools (install, unlock) read the disk passphrase
  # from secrets.yaml; no node declares it with sops-nix.
  encrypted = lib.filter (n: n.encrypt or false) (lib.attrValues vars.nodes);
in
{
  # Per node: its default SOPS file and each declared secret's file and key.
  # (A string: nix eval runs it against your flake.)
  apply = ''
    configs: builtins.mapAttrs (_: c: let s = c.config.sops; in {
      default = toString s.defaultSopsFile;
      secrets = builtins.mapAttrs (_: v: { key = v.key; file = toString v.sopsFile; }) s.secrets;
    }) configs
  '';

  # What the tools themselves read from secrets.yaml, from your settings:
  # key -> who uses it, in parentheses (no node to deploy it to).
  extra = lib.optionalAttrs (encrypted != [ ]) {
    disk_encryption_passphrase = [
      "(install, unlock: ${lib.concatMapStringsSep " " (n: n.hostname) encrypted})"
    ];
  };

  # The cluster SSH key's public half (vars.nix clusterSshKey): a private key
  # set as private_ssh_key must match it.
  clusterSshKey = vars.clusterSshKey or "";

  # How each kind is made. generate: random hex of that many bytes, made by
  # `sync` when missing (and `set --generate`). hash: what you type is stored
  # as a sha512-crypt hash. guard: already set, a new value needs --force (or
  # a yes in a terminal): what holds on to the old one. refuse: `set` won't,
  # and says what will.
  kinds = {
    k3s_token = {
      generate = 32;
      about = "the cluster's join token (k3s)";
      guard = "The cluster keeps the token it was created with: a new one here locks the nodes out of it at their next k3s restart. Change it in the cluster as well, before the nodes get it: on a master, sudo k3s token rotate --new-token <the new one> (nixlab secrets get k3s_token prints it once it's set).";
    };
    disk_encryption_passphrase = {
      generate = 32;
      about = "unlocks the encrypted disks when the TPM doesn't (nixlab unlock); write it down somewhere safe too";
      guard = "Encrypted disks keep the passphrase they were installed with: nixlab unlock would give them the new one, which they don't know. Add it to each encrypted disk first (on the node: sudo cryptsetup luksAddKey <its LUKS partition>), then remove the old one.";
    };
    ups_password = {
      generate = 16;
      about = "the nodes' password with the UPS's NUT server (ups)";
    };
    user_password = {
      hash = true;
      about = "your user's password on the nodes (sudo, the console), stored hashed";
    };
    private_ssh_key = {
      sshKey = true;
      about = "the cluster SSH key's private half: nixlab secrets set private_ssh_key < ~/.ssh/nixlab-cluster";
    };
    cluster_age_key = {
      about = "the cluster's own age key";
      refuse = "cluster_age_key is made and replaced by: nixlab secrets split-key (it also re-encrypts secrets/k8s/ for it).";
    };
    tailscale_auth_key = {
      about = "a reusable auth key with the tag tag:nixlab, from Tailscale's admin console (Settings, Keys)";
    };
  };
  # Kinds by name prefix (a name that's no kind above).
  prefixes = {
    nas_password_ = {
      generate = 16;
      about = "a NAS user's Samba password (nas.users): nixlab secrets get prints it, to give them";
    };
  };
}
