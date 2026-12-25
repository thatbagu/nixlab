# An entry of your own with the name of one of nixlab's wins over it: here
# nixlab's Jellyfin on another port, and with no Kubernetes side of its
# own (removed below), so it still shows the NixOS-image fallback and the
# warnings around it.
{ lib, images, ... }:
let
  nixlab = import ../../catalog/jellyfin.nix { inherit lib images; };
in
(removeAttrs nixlab [ "kubernetes" ])
// {
  meta = nixlab.meta // {
    description = "Jellyfin, from your own catalog.";
    # No Kubernetes side of its own here (removed above): one recommended
    # form, not nixlab's full switching (docs/catalog-entries.md, "Catalog
    # tiers").
    tier = "standard";
  };
  native = nixlab.native // {
    port = 8097;
  };
  volumes = nixlab.volumes // {
    var-lib-jellyfin = nixlab.volumes.var-lib-jellyfin // {
      kubernetes = nixlab.volumes.var-lib-jellyfin.native;
    };
  };
}
