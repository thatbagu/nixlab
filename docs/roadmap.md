# Roadmap

This page is for anyone deciding whether nixlab fits their plans. It shows what's coming and in what order. It's a direction, not a schedule: nothing here is promised for a particular release, and the order can change.

The order follows one idea: first make what you already run safer and easier to change, then add what you'll want to run next.

## Now

These are built and tested on `main`, and come out with an upcoming release:

- **Four DNS servers to choose from.** Pi-hole, Blocky, AdGuard Home and Technitium. You can switch between them with one setting. DNSSEC validation is on by default where the server supports it.
- **Nextcloud from its official Helm chart, with your data.** Switching Nextcloud between running natively, as a NixOS image and from the chart now carries its files and database in both directions.
- **Safer app switching.** Apps can add their own steps to a switch, for example turning on maintenance mode first. A switch that's interrupted resumes on its own. You can allow or refuse each direction separately.
- **Automatic version updates.** Each catalog app says whether its Kubernetes image follows nixpkgs or the other way round, and nixlab updates both sides together, hashes included.
- **Easier docs and a new website.** Shorter sentences, a glossary, and a home at [nixlab.sh](https://nixlab.sh).

## Next

### New apps

- **First batch:** Immich (photo backup), Paperless-ngx (documents), Home Assistant (home automation), and Audiobookshelf and Navidrome (audiobooks and music).
- **App stacks.** One setting turns on a group of apps that work together, with their shared storage, connections and keys already wired.
- **A media stack:** Sonarr, Radarr, Lidarr, Prowlarr, Bazarr, Jellyseerr and a download client, connected to Jellyfin and your NAS. nixlab ships the software and its wiring. Which sources you connect is up to you.

### Changing big decisions after install

Today, some choices are fixed when you install. These make them switchable, with your data:

- **Storage:** Longhorn or the simpler local storage.
- **Size:** one machine or a cluster.
- **Network:** flannel or Cilium.

### Seeing and protecting your lab

- **Central logs.** Every node's and app's logs in one place, searchable, kept for a set time.
- **A second login factor.** One-time codes or passkeys for nixlab's login and single sign-on.
- **Protection for public apps.** Rate limits and automatic bans for repeated failed logins, on every gateway nixlab supports.
- **Storage for switching inside your lab.** An optional S3 store in the lab itself, so moving an app between runtimes doesn't need a cloud account.

## Later

- **Independence from GitHub.** Your lab's code, checks and updates hosted on the lab itself, with GitHub as an optional mirror.
- **More hardening.** Default resource limits and security policies for pods, scanning of running images for known vulnerabilities, and scheduled test restores of your backups.
- **A Cilium-only edge.** Labs that run fully on Cilium can drop the separate HAProxy edge proxy.

## Always

- **New catalog apps over time,** picked by what people ask for.
- **Everything kept current and tested.** Updates are tested in CI before they reach you.

## Ask for something

Want an app or a feature? Open an issue on [GitHub](https://github.com/thatbagu/nixlab/issues). Requests decide which apps come next.
