{
  meta = {
    category = "Media";
    description = "Stream your movies, shows and music to any device.";
    homepage = "https://jellyfin.org";
    health = "/health";
    exposure = "lan";
  };
  # Its NixOS module: natively, or as a NixOS image on Kubernetes (allowed).
  # Its data. (Named as its volume was before volumes had names: its claim
  # and backups keep theirs.)
  volumes.var-lib-jellyfin = {
    size = "10Gi";
    native = "/var/lib/jellyfin";
  };
  native = {
    port = 8096;
    nixos = app: { services.jellyfin.enable = true; };
  };
}
