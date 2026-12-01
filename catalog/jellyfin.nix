{
  meta = {
    category = "Media";
    description = "Stream your movies, shows and music to any device.";
    homepage = "https://jellyfin.org";
    health = "/health";
    exposure = "lan";
  };
  # Its NixOS module: natively, or as a NixOS image on Kubernetes (allowed).
  native = {
    port = 8096;
    state = {
      "/var/lib/jellyfin" = "10Gi";
    };
    nixos = app: { services.jellyfin.enable = true; };
  };
}
