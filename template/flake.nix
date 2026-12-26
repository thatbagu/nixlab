{
  description = "My homelab, built with nixlab";

  # nixlab is the platform: NixOS, k3s, Argo CD, storage, DNS, VPN, backups,
  # monitoring. This repo is only your configuration. Upgrade nixlab with:
  #   nix flake update nixlab
  inputs.nixlab.url = "github:nixlab-sh/nixlab/v0.41.0";

  # vars.nix, secrets.yaml, hosts/, apps/ and catalog/ (catalog entries of
  # your own: catalog/_example.nix) next to this file. mkFlake takes more
  # options (extra NixOS modules, extraCatalog, ...): see nixlab's
  # docs/configuration.md.
  outputs = { nixlab, ... }: nixlab.lib.mkFlake { src = ./.; };
}
