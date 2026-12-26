# Roadmap

This page is for anyone deciding whether nixlab fits their plans. It shows what's coming and in what order. It's a direction, not a schedule: nothing here is promised for a particular release, and the order can change.

The order follows one idea: first make what you already run safer and easier to change, then add what you'll want to run next.

## Now

These are built and tested on `main`, on their way to you:

- **Immich.** Back up and browse your photos and videos, with face recognition and search.
- **Home Assistant.** Your smart home's dashboard and automations.
- **Navidrome and Audiobookshelf.** Stream your music library and your audiobooks.
- **Authelia, a second way to sign in.** Its own login, with a password of your own and a second factor (one-time codes or passkeys), alongside nixlab's original sign-on.
- **A page for every app, and an Apps page on the website.** What each app is, how to turn it on, and its own settings, all in one place; browse and filter them on [nixlab.sh](https://nixlab.sh).

## Next

- **A simpler inside.** Every feature, sign-on, storage, networking, and so on, moves into one folder of nixlab's own code, making it easier to extend.
- **What every lab runs, on the Apps page.** The built-in parts (DNS server, gateway, sign-on, certificates, storage, monitoring, backups, VPN) shown next to the apps, with how to choose each one.
- **Checked updates.** Image signatures verified before an update merges by itself, where the upstream project signs its images.

### Running alongside a hypervisor

- **nixlab as a virtual machine.** Proxmox, virt-manager, VirtualBox or Hyper-V: the right guest tools turned on by themselves, and a tested guide for each.
- **Your cluster on one Proxmox box.** nixlab creates its own machines as VMs through Proxmox, so trying a three-machine cluster needs only one computer.

### Moving to nixlab from elsewhere

- **Guides for each starting point.** Docker Compose, Unraid, TrueNAS, CasaOS, Umbrel, YunoHost, Proxmox and Kubernetes, step by step.
- **Commands that do the moving.** Import an app's data, turn a Compose file into apps, bring secrets over (from agenix or `.env` files), and import DNS records and proxy routes, with a dry run first that shows what maps where.

### More ways to sign in

- **Pocket ID, Authentik and Kanidm.** More sign-on providers to choose from, alongside Dex and Authelia.

### More apps

- **Paperless-ngx and Syncthing.** Scan and search your documents; sync files between your own devices.
- **App stacks.** One setting turns on a group of apps that work together, with their storage, connections and keys already wired.
- **A media stack.** Sonarr, Radarr, Lidarr, Prowlarr, Bazarr, a request tool and a download client, connected to Jellyfin and your NAS.
- **Plex.** An alternative to Jellyfin, off by default.
- **A dashboard.** One page linking to all your apps.
- **More apps people ask for.** Budgeting, recipes, an RSS reader, bookmarks, PDF tools, notes, books, retro games, and automation.

#### What's coming to the catalog

Roughly in this order, picked from real usage data (self-hosting surveys and other catalogs' most-deployed apps):

- **Documents and file sync.** Paperless-ngx, Syncthing.
- **A media stack, and Plex.** Sonarr, Radarr, Lidarr, Prowlarr, Bazarr, a request tool, a download client, and Plex as an alternative to Jellyfin.
- **A dashboard,** generated from the catalog.
- **Budgeting, recipes, bookmarks, notes and more.** Actual Budget, Mealie, an RSS reader, bookmarking, PDF tools, a notes app, an ebook or ROM library, and workflow automation.
- **Local AI.** Ollama and Open WebUI.
- **Game servers,** starting with Minecraft.
- **The fediverse, and nixlab's own chat room.** GoToSocial, Lemmy, Mastodon, PeerTube and more, plus a Matrix chat room for the community.

Many of the simpler apps on this list are good first contributions: one container, no runtime switching to design. Open ones are labelled [`good first issue`](https://github.com/nixlab-sh/nixlab/labels/good%20first%20issue). Don't see the app you want? [Request it](https://github.com/nixlab-sh/nixlab/issues/new?template=request-app.yml).

### Developer tools

- **Run your own CI, a container registry and a Nix package cache.** Plus VS Code in the browser, error tracking, and analytics for your own apps.

### Local AI

- **Ollama and Open WebUI.** Run language models on your own hardware, with a chat interface.

## Later

- **Game servers,** starting with Minecraft.
- **Email.** Send through a relay, or host your own mail server.
- **nixlab as your hypervisor.** Run virtual machines as apps (Home Assistant OS, Windows, pfSense or OPNsense), with backups and the gateway like any app.
- **The fediverse, and nixlab's own chat room.** GoToSocial, Lemmy, Mastodon, PeerTube and more, plus a Matrix chat room for the nixlab community.
- **More hardening.** Central logs, protection for public apps, scanning running images for known vulnerabilities, and scheduled test restores of your backups.
- **Changing big decisions after install.** Storage (including an existing NAS for your apps' data), the size of your lab, and its network, switchable with your data kept.
- **Independence from GitHub.** Your lab's code, checks and updates hosted on the lab itself, with GitHub as an optional mirror.
- **nixlab for everyone.** A guided installer (on Windows too) and simpler day-to-day tools, for people who don't use a terminal. Once the base is stable.

## Road to 1.0

nixlab stays 0.x, where a release may still rename settings, until all of these are true:

- **Stable settings and catalog format.** `vars.nix` and the catalog entry format stop changing shape, and any later rename comes with `nixlab doctor --fix` or written migration steps.
- **Proven on real hardware.** Both ways to run (one box without Kubernetes, and a cluster) validated on real machines: the maintainer's and a few outside labs.
- **Verified images.** Container images checked against their signatures (cosign) before they run.
- **Grow and shrink without reinstalling.** One machine becomes a cluster, and a cluster becomes one machine, with every app's data carried along.
- **Launched, and listened to.** The public launch has happened, and the first round of outside feedback is addressed.

## Always

- **New catalog apps over time,** picked by what people ask for.
- **Everything kept current and tested.** Updates are tested in CI before they reach you.

## Ask for something

Want an app or a feature? Open an issue on [GitHub](https://github.com/nixlab-sh/nixlab/issues). Requests decide which apps come next.
