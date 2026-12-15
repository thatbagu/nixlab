# Jellyfin's prose, merged into catalog/jellyfin.nix's meta.docs by the
# catalog loader (lib/catalog.nix): never in the entry itself (it's hashed
# into its NixOS image's tag). docs/catalog-entries.md, "Docs for your
# entry".
{
  firstSteps = [
    "`apps.jellyfin.enable = true;` brings it up at `https://jellyfin.<domain>`."
    "Add your libraries from its own setup wizard on first visit: nixlab doesn't configure Jellyfin itself, only runs it."
  ];
}
