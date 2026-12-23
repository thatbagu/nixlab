<!-- Generated from catalog/signal-proxy.nix by catalog/_apps-page.nix: don't edit
     by hand. Regenerate: nix run .#fix -->
<a id="app-signal-proxy"></a>
# Signal Proxy

A Signal TLS proxy at signal.&lt;domain&gt;, for people where Signal is blocked (needs Cloudflare).

[Homepage](https://github.com/signalapp/Signal-TLS-Proxy).

```nix
apps.signal-proxy.enable = true;
```

## Getting started

1. `apps.signal-proxy.enable = true;` needs Cloudflare (`cloudflare.enable`) for its certificate.
2. It's public by nature, a proxy for people elsewhere where Signal is blocked: give them `signal.<domain>` as a TLS proxy in the Signal app's settings.

## Settings every app has

| Setting | For Signal Proxy |
|---|---|
| [`runtime`](../options/apps.html#apps.<name>.runtime) | kubernetes |
| [`exposure`](../options/apps.html#apps.<name>.exposure) | default `"public"` |
| [`auth`](../options/apps.html#apps.<name>.auth) | off by default |
| [`allowFrom`](../options/apps.html#apps.<name>.allowFrom) | none by default |
| [`calls`](../options/apps.html#apps.<name>.calls) | none by default |
| [`vpnGroups`](../options/apps.html#apps.<name>.vpnGroups) | every VPN user by default |
