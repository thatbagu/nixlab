<!-- Generated from the interfaces' own docs fields by
     modules/core/_page.nix: don't edit by hand.
     Regenerate: nix build .#checks.x86_64-linux.interfaces-reference -o result && cp result docs/interfaces.md -->
# Interfaces Reference

One row per interface ([Choosing the Core](./choices.md) has the trade-offs and defaults).

| Interface | What it is | Implementations | Switch | How | Test |
|---|---|---|---|---|---|
| core-dns | The lab's DNS (Pi-hole): the names it serves, decided once, on Kubernetes or natively. | kubernetes, native | downtime | turning kubernetes.enable off needs every app native first (docs/choices.md, Kubernetes, or not); on, Pi-hole's native records give way to ExternalDNS at the next deploy. | — |
| core-gateway | Routes, certificates and who reaches each app, decided once; Traefik (or Cilium's gateway) on Kubernetes, Caddy natively. | kubernetes, native | downtime | turning kubernetes.enable off needs every app native first (docs/choices.md, Kubernetes, or not); on, Caddy's routes give way to the Kubernetes gateway at the next deploy. Traefik or Cilium's gateway, within Kubernetes, is a separate live switch (docs/choices.md, Gateway: Traefik or Cilium's). | — |
| core-monitoring | What monitoring alerts on and scrapes, decided once; Prometheus and Alertmanager on Kubernetes or natively. | kubernetes, native | downtime | turning kubernetes.enable off needs every app native first (docs/choices.md, Kubernetes, or not); on, the native services stop and the Kubernetes ones take over at the next deploy. | — |
| core-status | The status page (Gatus): every app monitored, decided once, on Kubernetes or natively. | kubernetes, native | downtime | turning kubernetes.enable off needs every app native first (docs/choices.md, Kubernetes, or not); on, Gatus moves from the gateway's node to its own pod at the next deploy. | — |
| core-vpn | The VPN's peers, sites and firewall, decided once; WireGuard on Kubernetes or natively. | kubernetes, native | downtime | turning kubernetes.enable off needs every app native first (docs/choices.md, Kubernetes, or not); on, the VPN moves into its own pod at the next deploy. | — |
| gitops | The GitOps engine deploying everything: Argo CD (a web UI), Flux (lighter), or none. | argocd, flux | live | change gitops.engine (or turn GitOps off) and deploy: the master removes the engine no longer in use, keeping everything it deployed, and the new one takes over as it is (docs/choices.md, GitOps: Argo CD, Flux, or none). | `vm-gitops-switch` |
| network | The pod network and load balancer: flannel (k3s' built-in) or Cilium (eBPF, one component fewer). | cilium, flannel | reinstall | the pod network is under everything: every pod would need restarting on the new network. A guided switch with a few minutes of downtime is planned (docs/choices.md, Network stack: flannel or Cilium). | — |
