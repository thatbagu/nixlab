# Uptime Kuma's prose, merged into catalog/uptime-kuma.nix's meta.docs by
# the catalog loader (lib/catalog.nix): never in the entry itself (it's
# hashed into its NixOS image's tag). docs/catalog-entries.md, "Docs for
# your entry".
{
  firstSteps = [
    "`apps.uptime-kuma.enable = true;` brings it up at `https://uptime-kuma.<domain>`."
    "Sign in as `admin`, made at its first start: get its password with `nixlab secrets get uptime_kuma_admin_account_password` (change it in its settings after, if you like), then add what you want watched."
  ];
}
