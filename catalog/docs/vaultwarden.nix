# Vaultwarden's prose, merged into catalog/vaultwarden.nix's meta.docs by
# the catalog loader (lib/catalog.nix): never in the entry itself (it's
# hashed into its NixOS image's tag). docs/catalog-entries.md, "Docs for
# your entry".
{
  firstSteps = [
    ''`apps.vaultwarden.enable = true;` brings it up at `https://vaultwarden.<domain>`, reachable only through the VPN by default (`exposure = "vpn"`).''
    "Point the Bitwarden apps at it as a self-hosted server. With single sign-on, VPN users sign in through it."
  ];
}
