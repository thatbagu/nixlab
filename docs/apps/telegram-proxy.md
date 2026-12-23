<!-- Generated from catalog/telegram-proxy.nix by catalog/_apps-page.nix: don't edit
     by hand. Regenerate: nix run .#fix -->
<a id="app-telegram-proxy"></a>
# Telegram Proxy

A Telegram proxy on port 443, disguised as HTTPS, for people where Telegram is blocked.

[Homepage](https://github.com/9seconds/mtg).

```nix
apps.telegram-proxy.enable = true;
```

## Getting started

1. `apps.telegram-proxy.enable = true;` shares port 443 with the gateway, behind the edge proxy, with no native counterpart.
2. Share `telegram.<domain>:443` with the secret `"ee" + <nixlab secrets get telegram_proxy_secret> + hex("www.google.com")`, for people where Telegram is blocked.

## Settings every app has

| Setting | For Telegram Proxy |
|---|---|
| [`runtime`](../options/apps.html#apps.<name>.runtime) | kubernetes |
| [`exposure`](../options/apps.html#apps.<name>.exposure) | default `"public"` |
| [`auth`](../options/apps.html#apps.<name>.auth) | off by default |
| [`allowFrom`](../options/apps.html#apps.<name>.allowFrom) | none by default |
| [`calls`](../options/apps.html#apps.<name>.calls) | none by default |
| [`vpnGroups`](../options/apps.html#apps.<name>.vpnGroups) | every VPN user by default |
