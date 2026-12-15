# telegram-proxy's prose, merged into catalog/telegram-proxy.nix's
# meta.docs by the catalog loader (lib/catalog.nix): never in the entry
# itself (it's hashed into its NixOS image's tag). docs/catalog-entries.md,
# "Docs for your entry".
{
  firstSteps = [
    "`apps.telegram-proxy.enable = true;` shares port 443 with the gateway, behind the edge proxy, with no native counterpart."
    ''Share `telegram.<domain>:443` with the secret `"ee" + <nixlab secrets get telegram_proxy_secret> + hex("www.google.com")`, for people where Telegram is blocked.''
  ];
}
