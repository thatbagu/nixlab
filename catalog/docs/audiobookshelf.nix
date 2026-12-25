# Audiobookshelf's prose, merged into catalog/audiobookshelf.nix's
# meta.docs by the catalog loader (lib/catalog.nix): never in the entry
# itself (it's hashed into its NixOS image's tag). docs/catalog-entries.md,
# "Docs for your entry".
{
  firstSteps = [
    "`apps.audiobookshelf.enable = true;` brings it up at `https://audiobookshelf.<domain>`."
    "Sign in as `root`: get its password with `nixlab secrets get audiobookshelf_admin_account_password`. With single sign-on, use its OpenId login instead."
    "Add your audiobooks and podcasts as libraries from its own UI, pointed at folders of your own: nixlab doesn't import one itself, only runs it."
  ];
  notes = [
    "Its library folders aren't wired up here (the same as Jellyfin's): point it at them yourself, e.g. a path bind-mounted in through `apps.audiobookshelf.kubernetes.extraMounts` / `.native`."
  ];
}
