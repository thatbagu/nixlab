# signal-proxy's prose, merged into catalog/signal-proxy.nix's meta.docs by
# the catalog loader (lib/catalog.nix): never in the entry itself (it's
# hashed into its NixOS image's tag). docs/catalog-entries.md, "Docs for
# your entry".
{
  firstSteps = [
    "`apps.signal-proxy.enable = true;` needs Cloudflare (`cloudflare.enable`) for its certificate."
    "It's public by nature, a proxy for people elsewhere where Signal is blocked: give them `signal.<domain>` as a TLS proxy in the Signal app's settings."
  ];
}
