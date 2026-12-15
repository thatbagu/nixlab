# Forgejo's prose, merged into catalog/forgejo.nix's meta.docs by the
# catalog loader (lib/catalog.nix): never in the entry itself (it's hashed
# into its NixOS image's tag). docs/catalog-entries.md, "Docs for your
# entry".
{
  firstSteps = [
    "`apps.forgejo.enable = true;` brings it up at `https://forgejo.<domain>`."
    "Sign in as `nixlab`, an admin it makes for itself; its password is in `/var/lib/forgejo/nixlab-admin-password`. Sign-ups are closed unless single sign-on is on, which lets VPN users in."
    "List repositories to mirror in `apps.forgejo.mirrors`: it creates and keeps them in sync hourly, owned by `nixlab`."
  ];
}
