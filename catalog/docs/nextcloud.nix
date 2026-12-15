# Nextcloud's prose, merged into catalog/nextcloud.nix's meta.docs by the
# catalog loader (lib/catalog.nix): never in the entry itself (it's hashed
# into its NixOS image's tag). docs/catalog-entries.md, "Docs for your
# entry". Its longer guide stays at docs/nextcloud.md (meta.guide).
{
  firstSteps = [
    ''`apps.nextcloud.enable = true;` brings it up at `https://nextcloud.<domain>`, reachable only through the VPN by default (`exposure = "vpn"`).''
    "Sign in as `admin`, for emergencies: get its password with `nixlab secrets get nextcloud_admin_account_password`. With single sign-on, VPN users sign in with \"Log in with VPN\" instead."
  ];
  notes = [
    "See [nextcloud](../nextcloud.md) for its backups and moving from another instance."
  ];
}
