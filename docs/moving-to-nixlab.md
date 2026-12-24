# Moving to nixlab

This part is for you if you already run a homelab somewhere else and want to move it to nixlab. It covers trying nixlab safely, bringing your apps and their data over, and keeping a way back.

## How a move works

1. **Try it first, without touching your current setup.** Run nixlab in a virtual machine (see [Before you install](./getting-started.md#before-you-install)), or on a spare machine. Your current setup keeps running the whole time.
2. **Take stock of what you run.** List your apps, where each one keeps its data, which use a database, and the addresses and DNS names you rely on.
3. **Map each app to nixlab.**
   - **It's in the [App Catalog](./catalog.md):** turn it on with one line, such as `apps.jellyfin.enable = true;`.
   - **It isn't, but you have a Compose file for it:** run that file as is, as one app ([Apps in Depth](./app-modules.md)).
   - **Anything else:** describe it as an app of your own ([Apps in Depth](./app-modules.md)).
4. **Bring the data over,** one app at a time: [Bringing Your Data](./importing-data.md).
5. **Switch over** your DNS and router settings once each app works on nixlab. Keep the old setup until you're sure; switching back is a DNS change.

## From where

| You're coming from | Start here |
|---|---|
| Your own NixOS flake | [Coming From Your Own Flake](./coming-from-nixos.md) |
| Docker Compose (also Portainer, Dockge) | [Bringing Your Data](./importing-data.md), and Compose files as apps in [Apps in Depth](./app-modules.md). A step-by-step guide is planned. |
| Unraid, TrueNAS SCALE, Synology | [Bringing Your Data](./importing-data.md): each app's folder (for example Unraid's `appdata/<app>`) is what you copy. Guides are planned. |
| CasaOS, Umbrel, YunoHost | Docker underneath: the same as Docker Compose. Guides are planned. |
| Proxmox (one container or VM per app) | [Bringing Your Data](./importing-data.md), app by app. A guide is planned. |
| Kubernetes with Helm | Your charts can run as apps ([Adding Your Own Charts](./adding-charts.md)); data moves with the app's own tools or a volume copy. A guide is planned. |

Commands that do the copying and mapping for you (importing an app's data, a Compose file, secrets and DNS records) are on the [roadmap](./roadmap.md). Until then, these pages show the manual way, step by step.
