# Navidrome's prose, merged into catalog/navidrome.nix's meta.docs by the
# catalog loader (lib/catalog.nix): never in the entry itself (it's hashed
# into its NixOS image's tag). docs/catalog-entries.md, "Docs for your
# entry".
{
  firstSteps = [
    "`apps.navidrome.enable = true;` brings it up at `https://navidrome.<domain>`."
    "Make your own account from its own UI on first visit: its first account is its admin. nixlab doesn't make one for you."
    "Add your music as a library, pointed at a folder of your own: nixlab doesn't import one itself, only runs it."
    "Any Subsonic-compatible app (its own apps, or a third party's) plays your library: point it at `https://navidrome.<domain>` with your Navidrome account."
  ];
  notes = [
    "Its library folder isn't wired up here (the same as Jellyfin's): point it at one yourself, e.g. a path bind-mounted in through `apps.navidrome.kubernetes.extraMounts` / `.native`."
    "No single sign-on: see the note next to `meta` in catalog/navidrome.nix for why."
  ];
}
