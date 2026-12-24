# Immich's prose, merged into catalog/immich.nix's meta.docs by the
# catalog loader (lib/catalog.nix): never in the entry itself (it's hashed
# into its NixOS image's tag). docs/catalog-entries.md, "Docs for your
# entry".
{
  firstSteps = [
    "`apps.immich.enable = true;` brings it up at `https://immich.<domain>`."
    "Sign in as `nixlab` (email `admin@immich.local`): get its password with `nixlab secrets get immich_admin_account_password`. With single sign-on, use its OIDC login instead."
    "Add your photos and videos from its own apps, or upload them through its web client: nixlab doesn't import a library itself, only runs it."
  ];
  notes = [
    "Its Kubernetes side is a NixOS image by default; the official chart is opt-in (`apps.immich.kubernetesSide = \"chart\";`), because switching to or from it doesn't carry its database yet (catalog/handover/immich.nix)."
  ];
}
