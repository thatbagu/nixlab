# { lib, images, ... }: both the NixOS module (natively, or as a NixOS
# image on Kubernetes) and its official image (docker.io/deluan/navidrome,
# on Kubernetes): no maintained Helm chart exists, so it's run directly,
# the way catalog/jellyfin.nix and catalog/home-assistant.nix run theirs.
{ lib, images, ... }:

let
  port = 4533;
  # Its data: its database and its own cache, under one directory either
  # way (its own defaults, relative to its working directory). Natively
  # /var/lib/navidrome (the module's own StateDirectory); its image's own
  # default is /data (its documented volume, ND_DATAFOLDER): the same
  # layout either way, one claim, one restic repository.
  data = {
    size = "1Gi";
    native = "/var/lib/navidrome";
    kubernetes = "/data";
  };
in
{
  # nixpkgs' navidrome is the source of truth: the image's tag is its
  # version (set by `nix run .#fix`, never bumped by Renovate).
  version.follows = "nixpkgs";
  meta = {
    category = "Media";
    title = "Navidrome";
    icon = "navidrome";
    description = "Stream your music library, with the Subsonic API: any Subsonic-compatible app plays it. Make your own account from its own UI on first visit: its first account is its admin.";
    homepage = "https://www.navidrome.org";
    health = "/ping";
    exposure = "lan";
    # Full runtime switching: native + Kubernetes (its image), handover and
    # parity, both below (docs/catalog-entries.md, "Catalog tiers").
    tier = "popular";
    # No single sign-on: Navidrome has no OpenID Connect provider of its
    # own, only reverse-proxy headers (ExtAuth.TrustedSources and
    # ExtAuth.UserHeader, "Remote-User" by default). Wiring that up would
    # mean putting it behind nixlab's own login wall (apps.navidrome.auth
    # = true, the only thing here that sets a trusted header generically):
    # that wall also covers its Subsonic API, which has no browser and no
    # cookie for a forward-auth page to answer, so it would lock out every
    # Subsonic app the same way turning auth on would break Home
    # Assistant's Companion app (catalog/home-assistant.nix). Left off by
    # default; a web-UI-only lab can still turn apps.navidrome.auth = true
    # on itself.
  };
  volumes.data = data;
  native = {
    inherit port;
    nixos = _: {
      services.navidrome = {
        enable = true;
        settings = {
          # The gateway may be on another node (the firewall still keeps
          # the port to it): the module's own default, localhost only,
          # never reaches it (Navidrome's own binary default, unlike the
          # module's, is already "0.0.0.0").
          Address = "0.0.0.0";
          inherit port;
        };
      };
    };
  };
  # Its official image, as its own unprivileged user (uid 1000: any port
  # above 1024 binds without a privilege neither side has), its data at
  # the paths above.
  kubernetes = _: {
    image = images.navidrome;
    runAsUser = 1000;
    container.securityContext = {
      allowPrivilegeEscalation = false;
      capabilities.drop = [ "ALL" ];
    };
  };
  # Its own library (your music), added by pointing it at a folder:
  # not wired up here, the same as catalog/jellyfin.nix's own media
  # (docs/nas.md): nixlab has no mechanism yet for a Kubernetes pod to
  # mount one of the NAS's shares, nor, for a native app, a share from a
  # node outside the NAS. Point it at a library some other way (e.g. a
  # path already on the node, bind-mounted in through
  # apps.navidrome.kubernetes.extraMounts / .native, with
  # apps.navidrome.native.services.navidrome.settings.MusicFolder or
  # apps.navidrome.kubernetes.env.ND_MUSICFOLDER set to match), or add it
  # once nixlab has that mechanism.
  #
  # Both sides: the same port, listening beyond localhost, and the port
  # reached only through the gateway (natively the module doesn't open its
  # own firewall port; on Kubernetes no host port or host network, behind
  # the namespace's isolation).
  parity = {
    native =
      config:
      let
        inherit (config.services.navidrome) settings;
      in
      {
        address = settings.Address;
        port = settings.Port;
        reachedBy =
          if
            !config.networking.firewall.enable
            || config.services.navidrome.openFirewall
            || lib.elem settings.Port config.networking.firewall.allowedTCPPorts
          then
            "anyone"
          else
            "gateway";
      };
    kubernetes =
      k:
      let
        inherit (k) args;
        env = args.env or { };
      in
      {
        address = env.ND_ADDRESS or "0.0.0.0";
        inherit port;
        reachedBy =
          if
            !(args.isolation or true)
            || (args.pod.hostNetwork or false)
            || lib.any (p: p ? hostPort) (args.container.ports or [ ])
          then
            "anyone"
          else
            "gateway";
      };
  };
  # docker.io/deluan/navidrome's own layout (data above) needs no override.
  # LinuxServer's own image (lscr.io/linuxserver/navidrome) is popular and
  # maintained, but lays everything under its own convention, /config,
  # instead of a separate /data.
  import.alternatives = [ "lscr.io/linuxserver/navidrome" ];
  import.paths."lscr.io/linuxserver/navidrome".data = "/config";
}
