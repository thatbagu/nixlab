# Network and DNS

Your domain and LAN, the services' addresses, the VPN and the edge proxy. All of these go in `vars.nix`.

<!-- Generated from modules/vars/options.nix (nix build .#options-doc): don't edit by hand. -->

<a id="domain"></a>
- **`domain`**: Your domain: apps are at https://&lt;app&gt;.&lt;domain&gt;. With Cloudflare, a domain it manages.
  <br>*string*
<a id="acmeEmail"></a>
- **`acmeEmail`**: Without Kubernetes, with Cloudflare: the email of the gateway's Let's Encrypt account. Null: admin@&lt;domain&gt;.
  <br>*null or string*, default `null`
<a id="upstreamDns"></a>
- **`upstreamDns`**: The DNS server behind Pi-hole, usually your router (without Pi-hole, the VPN's).
  <br>*DNS server's address (like 192.168.1.1)*, default `"192.168.1.1"`
<a id="metallbPool"></a>
- **`metallbPool`**: MetalLB's address pool: in your LAN, outside your DHCP range.
  <br>*string*, default `""`
<a id="wireguardIp"></a>
- **`wireguardIp`**: The VPN's address (from the MetalLB pool).
  <br>*null or IPv4 address (like 192.168.1.10)*, default `null`
<a id="nginxIp"></a>
- **`nginxIp`**: The gateway's address (from the MetalLB pool): every app's HTTPS.
  <br>*null or IPv4 address (like 192.168.1.10)*, default `null`
<a id="lanGatewayIp"></a>
- **`lanGatewayIp`**: With Cilium's gateway (ingress.implementation = "cilium"): the address of the second gateway that serves the lan apps (exposure = "lan"), only to your LAN and the VPN. From the pool, and not forwarded by your router.
  <br>*null or IPv4 address (like 192.168.1.10)*, default `null`

<a id="cloudflare"></a>
## `cloudflare`

Cloudflare: Let's Encrypt certificates, public DNS records and DDNS. Off: an internal certificate authority.

<a id="cloudflare.ddns"></a>
- **`cloudflare.ddns`**: Keeping the public DNS records (vpn.&lt;domain&gt;, the proxies', your ddns.records) at your public IP.
<a id="cloudflare.ddns.enable"></a>
- **`cloudflare.ddns.enable`**: Keep them (every 5 minutes, or hourly with publicIp). Off: you manage the records yourself.
  <br>*boolean*, default `true`
<a id="cloudflare.ddns.records"></a>
- **`cloudflare.ddns.records`**: Your own records, besides nixlab's (one per name: yours win).
  <br>*list of (submodule)*, default `[ ]`
<a id="cloudflare.ddns.records.*.ip"></a>
- **`cloudflare.ddns.records.*.ip`**: Pinned to this address (e.g. a VPS's), never moved to your public IP.
  <br>*null or string*, default `null`
<a id="cloudflare.ddns.records.*.name"></a>
- **`cloudflare.ddns.records.*.name`**: The record's name, e.g. home.example.org.
  <br>*string*
<a id="cloudflare.ddns.records.*.proxied"></a>
- **`cloudflare.ddns.records.*.proxied`**: Through Cloudflare's proxy.
  <br>*boolean*, default `false`
<a id="cloudflare.ddns.records.*.zone"></a>
- **`cloudflare.ddns.records.*.zone`**: Its Cloudflare zone. Default: domain for a name under it, else the name itself.
  <br>*null or string*, default `null`
<a id="cloudflare.enable"></a>
- **`cloudflare.enable`**: Use Cloudflare (needs cloudflare_token in the secrets).
  <br>*boolean*, default `true`
<a id="cloudflare.publicIp"></a>
- **`cloudflare.publicIp`**: Your static public IP: the DNS records point there (no lookups). Null: DDNS follows your public IP.
  <br>*null or IPv4 address (like 192.168.1.10)*, default `null`


<a id="network"></a>
## `network`

The pod network and how services get LAN addresses.

<a id="network.stack"></a>
- **`network.stack`**: The network stack: flannel with MetalLB, or Cilium (eBPF: replaces kube-proxy, enforces network policy, gives services their addresses itself; needs the first master's address). See modules/k8s/backends/network/.
  <br>*one of "cilium", "flannel"*, default `"flannel"`


<a id="networkPolicies"></a>
## `networkPolicies`

Apps are isolated from each other: each app's namespace lets in only the gateway, the VPN (vpn apps), the status page, monitoring, its own pods and the apps it names in allowFrom (docs: Adding Apps, Isolation).

<a id="networkPolicies.enable"></a>
- **`networkPolicies.enable`**: Render the apps' NetworkPolicies (off: any pod in the cluster reaches any app).
  <br>*boolean*, default `true`


<a id="lan"></a>
## `lan`

Your home network.

<a id="lan.restrictClusterPorts"></a>
- **`lan.restrictClusterPorts`**: The ports the nodes use among themselves (the Kubernetes API, kubelet, flannel's VXLAN, MetalLB, NodePorts) answer only lan.subnet; SSH stays open. Recommended once lan.subnet is right (a wrong one cuts the nodes apart).
  <br>*boolean*, default `false`
<a id="lan.subnet"></a>
- **`lan.subnet`**: The LAN, e.g. for the VPN's "family" group.
  <br>*string*, default `"192.168.1.0/24"`


<a id="dns"></a>
## `dns`

The lab's DNS server: which one runs (dns.enable turns it on, dns.node and dns.address place it, whichever it is). More in the [guide](../choices.md#dns-provider-pi-hole-blocky-adguard-home-or-technitium-dns-server).

<a id="dns.address"></a>
- **`dns.address`**: The DNS server's address (from the MetalLB pool).
  <br>*null or IPv4 address (like 192.168.1.10)*, default `null`
<a id="dns.dnssec"></a>
- **`dns.dnssec`**: Validate DNSSEC on upstream (forwarded) lookups. One meaning for every provider (core/dns/'s own `dnssec` capability, docs/choices.md): Pi-hole, AdGuard Home and Technitium DNS Server each map it to their own validation setting (dns.dnssec in pihole.toml, dns.enable_dnssec, dnssecValidation); Blocky has no DNSSEC validation support at all, so the setting has no effect with it. On by default for the three that can: turn it off only if upstreamDns itself doesn't fully support DNSSEC (EDNS, DS/DNSKEY) - a forwarder that doesn't will make every forwarded lookup SERVFAIL, not just signed ones (DNSSEC validation support, TechnitiumSoftware/DnsServer's own wiki: it validates independently even behind a forwarder, never just trusting its AD bit).
  <br>*boolean*, default `true`
<a id="dns.enable"></a>
- **`dns.enable`**: Run the lab's DNS server (off: the VPN and your devices use upstreamDns).
  <br>*boolean*, default `kubernetes.enable`
<a id="dns.node"></a>
- **`dns.node`**: Without Kubernetes: the node that runs it, by its key in nodes or its hostname (default: the first master). Your devices and VPN clients use it as their DNS server: it needs its fixed address (nodes.&lt;name&gt;.address). Ignored with Kubernetes (k3s schedules it), with a warning.
  <br>*null or string*, default `the first master (by hostname)`
<a id="dns.provider"></a>
- **`dns.provider`**: Which DNS server: Pi-hole or AdGuard Home (a web UI, query log, routed names from ExternalDNS on Kubernetes) or Blocky (lighter, stateless, no UI: every name from the render) or Technitium DNS Server (a web UI and query log too, configured entirely through its own HTTP API). All four serve your routes, block Steven Black's list and forward the rest to upstreamDns. Switching is config only: edits made in Pi-hole's, AdGuard's or Technitium's UI and their query log don't carry over (docs/choices.md, DNS provider). See modules/core/dns/.
  <br>*one of "adguard", "blocky", "pihole", "technitium"*, default `"pihole"`


<a id="vpn"></a>
## `vpn`

The WireGuard VPN. More in the [guide](../wireguard.md).

<a id="vpn.enable"></a>
- **`vpn.enable`**: Run the VPN.
  <br>*boolean*, default `kubernetes.enable`
<a id="vpn.groups"></a>
- **`vpn.groups`**: VPN groups of your own, and changes to nixlab's (admin, family, friends, guests): allowedNetworks, ... (docs: WireGuard).
  <br>*attribute set of attribute set of anything*, default `{ }`
<a id="vpn.node"></a>
- **`vpn.node`**: Without Kubernetes: the node that runs WireGuard, by its key in nodes or its hostname (default: the first master). Your router forwards UDP 51820 to it: a node set here needs its fixed address (nodes.&lt;name&gt;.address). VPN-only apps need it on the gateway's node. Ignored with Kubernetes (k3s schedules it), with a warning.
  <br>*null or string*, default `the first master (by hostname)`
<a id="vpn.subnet"></a>
- **`vpn.subnet`**: The VPN's own addresses, a /24: the server is .1, users get .2 to .254.
  <br>*/24 subnet (like "10.0.100.0/24")*, default `"10.0.100.0/24"`


<a id="wireguardUsers"></a>
## `wireguardUsers`

VPN users, by name (docs: WireGuard). More in the [guide](../wireguard.md).

<a id="wireguardUsers.<name>.allowedIPs"></a>
- **`wireguardUsers.<name>.allowedIPs`**: What the user's client routes through the VPN (its config's AllowedIPs; docs: WireGuard, Choosing AllowedIPs).
  <br>*null or string*, default `null`
<a id="wireguardUsers.<name>.description"></a>
- **`wireguardUsers.<name>.description`**: A note on who this is.
  <br>*null or string*, default `null`
<a id="wireguardUsers.<name>.enabled"></a>
- **`wireguardUsers.<name>.enabled`**: Let the user connect.
  <br>*boolean*, default `false`
<a id="wireguardUsers.<name>.group"></a>
- **`wireguardUsers.<name>.group`**: The user's VPN group: admin, family, friends, guests, or one of vpn.groups. Needed to connect.
  <br>*null or string*, default `null`
<a id="wireguardUsers.<name>.ip"></a>
- **`wireguardUsers.<name>.ip`**: The user's VPN address: .2 to .254 of vpn.subnet (the server is .1), one per user.
  <br>*string*
<a id="wireguardUsers.<name>.publicKeySecret"></a>
- **`wireguardUsers.<name>.publicKeySecret`**: The SOPS secret with the user's WireGuard public key (nixlab add-wg-user makes it). Needed to connect.
  <br>*null or string*, default `null`
<a id="wireguardUsers.<name>.ssoUser"></a>
- **`wireguardUsers.<name>.ssoUser`**: The identity single sign-on gives them (default: their name): several devices of one person share it.
  <br>*null or login name (lowercase letters, digits, '.', '_' and '-', starting with a letter or digit)*, default `null`


<a id="edge"></a>
## `edge`

The edge proxy: HAProxy in front of the gateway, sharing port 443 by TLS server name and forwarding TCP ports. More in the [guide](../services.md).

<a id="edge.domains"></a>
- **`edge.domains`**: More domains whose HTTPS goes to the gateway, with all their subdomains (besides domain). Apps under them are public by default.
  <br>*list of string*, default `[ ]`
<a id="edge.enable"></a>
- **`edge.enable`**: Run the edge proxy.
  <br>*boolean*, default `false`
<a id="edge.tcp"></a>
- **`edge.tcp`**: Ports forwarded as raw TCP, each to a service's address and port.
  <br>*attribute set of string*, default `{ }`


