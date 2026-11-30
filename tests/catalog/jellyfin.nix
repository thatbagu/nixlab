# An entry of your own with the name of one of nixlab's wins over it: here
# nixlab's Jellyfin on another port.
let
  nixlab = import ../../catalog/jellyfin.nix;
in
nixlab
// {
  meta = nixlab.meta // {
    description = "Jellyfin, from your own catalog.";
  };
  native = nixlab.native // {
    port = 8097;
  };
}
