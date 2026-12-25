# { lib, images, ... }: Home Assistant, natively (nixpkgs' own module) or
# as its official image on Kubernetes (ghcr.io/home-assistant/home-assistant:
# no maintained Helm chart exists, so it's run directly, the way
# catalog/jellyfin.nix and catalog/vaultwarden.nix run theirs). Both sides
# write the same configuration.yaml (httpConfig below): `default_config`
# (what its own onboarding and first-run setup need) and the gateway's own
# addresses, trusted for X-Forwarded-For (without it HA refuses every
# request from a proxy it doesn't know: home-assistant.io/integrations/http).
# Never what a user sets through its own UI (areas, automations,
# dashboards: kept in its own storage, untouched).
{ lib, images, ... }:

let
  port = 8123;
  # Its data: everything under its config directory (configuration.yaml,
  # its database, its own storage, custom_components). Natively nixpkgs'
  # own default (services.home-assistant.configDir, "/var/lib/hass"); its
  # image's own is "/config" (its documented volume).
  configVolume = {
    size = "5Gi";
    native = "/var/lib/hass";
    kubernetes = "/config";
    # Its official image (no PUID/PGID of its own) runs as root but with
    # every capability dropped below (capabilities.drop = "ALL"): without
    # CAP_DAC_OVERRIDE, root is held to the same permission bits as anyone
    # else, so a restore that left /config owned by someone other than
    # root (the takeover job's own default) still locks it out - found as
    # a PermissionError on /config/.ha_run.lock, the first thing it opens.
    # Kubernetes' own restore chowns every volume that declares an owner
    # (modules/apps/handover/volumes.nix, script.nix's `own`); nothing
    # else here needs it (natively, systemd's StateDirectory already hands
    # it to "hass").
    owner.kubernetes = "0:0";
  };
  # Both sides' configuration.yaml. Not a secret, and not something its own
  # UI manages (areas, automations and dashboards live in its own
  # storage), so it's written the same way on both sides, every start,
  # over whatever was there before: an override instead
  # (apps.home-assistant.native for NixOS settings; on Kubernetes, switch
  # to its NixOS image for the same declarative config there).
  httpConfig = app: {
    use_x_forwarded_for = true;
    trusted_proxies = app.proxies or [ ];
  };
in
{
  version.follows = "nixpkgs";
  meta = {
    category = "Home Automation";
    title = "Home Assistant";
    icon = "home-assistant";
    description = "Your smart home's dashboard and automations. Finish its own setup (the \"owner\" account, your home's location) from its web page on first visit: nixlab only runs it.";
    homepage = "https://www.home-assistant.io";
    health = "/manifest.json";
    exposure = "lan";
    # Full runtime switching: native + Kubernetes (its image), handover and
    # parity, both below (docs/catalog-entries.md, "Catalog tiers").
    tier = "popular";
    # No single sign-on: Home Assistant has no OpenID Connect provider of
    # its own, so meta.sso stays unset (docs/catalog-entries.md).
    #
    # A login in front of it (apps.home-assistant.auth = true) works for
    # its web UI, but not for its mobile Companion app: the app calls its
    # REST and WebSocket API directly (no browser, no cookie for a
    # forward-auth page to set), so turning it on breaks the app, not
    # just adds a login screen to it.
  };
  native = {
    inherit port;
    nixos = app: {
      services.home-assistant = {
        enable = true;
        config = {
          default_config = { };
          http = httpConfig app;
        };
      };
    };
    # Its module's own preStart (symlinking configuration.yaml) runs as its
    # static user, "hass" (services.home-assistant's own, not a
    # DynamicUser: lib/native-state.nix's own remapping doesn't apply to
    # it, unlike e.g. catalog/uptime-kuma.nix's). nixlab's own persisted
    # directory is made root's (impermanence's default, found testing this
    # entry: its preStart's "ln" then refuses, "Permission denied"), so
    # it's handed to "hass" here, the same way every start.
    extra =
      _:
      { config, lib, ... }:
      lib.mkIf config.services.home-assistant.enable {
        systemd.tmpfiles.rules = [ "d ${configVolume.native} 0750 hass hass -" ];
      };
  };
  # Local device discovery (mDNS/SSDP for casting and smart-home devices,
  # Bluetooth, a USB Zigbee/Z-Wave stick) wants the host's own network and
  # devices: natively it already has both; here it's an ordinary pod,
  # behind the namespace's isolation like every other entry's, so
  # discovery is limited to what reaches it through the cluster's own
  # network. To allow it:
  #   apps.home-assistant.kubernetes = {
  #     pod.hostNetwork = true; # mDNS/SSDP over the LAN
  #     devices = [ "/dev/ttyUSB0" ]; # a Zigbee/Z-Wave stick
  #   };
  # (and, for Bluetooth, a privileged container of your own).
  kubernetes =
    app:
    let
      # Removes configuration.yaml before writing it fresh: found testing
      # the generic VM test's own runtime switch (tests/generate/catalog.nix,
      # the first one to ever take this entry through it), this otherwise
      # failed ("nonexistent directory") every time. Its claim's mount was
      # there (its own directory read fine); configuration.yaml inside it
      # wasn't a plain file to overwrite: natively, its NixOS module's own
      # preStart symlinks it (services.home-assistant's own configFile) to
      # /etc/home-assistant/configuration.yaml, itself in /nix/store - real
      # paths on the native side's own closure, carried over by the
      # takeover (the same volume, byte for byte) as a now-dangling
      # symlink on this plain container, which has neither. Writing
      # through it (the shell's `>` follows it) fails resolving its target's
      # own directory, not this one's.
      configScript = ''
        rm -f ${configVolume.kubernetes}/configuration.yaml
        cat > ${configVolume.kubernetes}/configuration.yaml <<CONFIG
        default_config:
        http:
          use_x_forwarded_for: true
          trusted_proxies: ${builtins.toJSON (httpConfig app).trusted_proxies}
        CONFIG
      '';
    in
    {
      image = images.home-assistant;
      container.securityContext = {
        allowPrivilegeEscalation = false;
        capabilities.drop = [ "ALL" ];
      };
      # Writes configuration.yaml before every start (the main container
      # has no module of its own to do it, unlike natively): the same
      # keys, from the same app.proxies, as httpConfig above.
      initContainers = [
        {
          name = "config";
          image = images.home-assistant;
          command = [
            "sh"
            "-c"
            configScript
          ];
          securityContext = {
            allowPrivilegeEscalation = false;
            capabilities.drop = [ "ALL" ];
          };
          volumeMounts = [
            {
              name = "home-assistant-var-lib-hass";
              mountPath = configVolume.kubernetes;
            }
          ];
        }
      ];
    };
  volumes.var-lib-hass = configVolume;
  # Its own startup cost (a sizeable Python import, its frontend assets),
  # not its steady memory, is the problem for a shared bucket: found
  # testing it packed with other entries, it contended for their VM's
  # cores badly enough that a neighbour's own health check timed out, long
  # before either was actually unhealthy. tests.isolated keeps it out of
  # every bucket but its own instead of trying to size that away. Still
  # covered by its own VM test too (tests/vm/catalog-home-assistant.nix):
  # up through the gateway, its onboarding API, and again after a restart.
  tests = {
    isolated = true;
    resources = {
      memoryMi = 2048;
      cores = 2;
    };
  };
  # Both sides: the same port, the gateway's addresses trusted the same
  # way (httpConfig, reflected here through each side's own rendering),
  # and the port reached only through the gateway (natively the module
  # opens no firewall port of its own; on Kubernetes no host port or host
  # network, behind the namespace's isolation, unless overridden above).
  parity = {
    native =
      config:
      let
        hcfg = config.services.home-assistant.config;
      in
      {
        inherit port;
        defaultConfig = hcfg ? default_config;
        trustedProxiesSet = (hcfg.http or { }) ? trusted_proxies;
        reachedBy =
          if
            !config.networking.firewall.enable || lib.elem port config.networking.firewall.allowedTCPPorts
          then
            "anyone"
          else
            "gateway";
      };
    kubernetes =
      k:
      let
        inherit (k) args;
        script = lib.concatMapStringsSep "\n" (c: lib.concatStringsSep " " (c.command or [ ])) (
          args.initContainers or [ ]
        );
      in
      {
        inherit port;
        defaultConfig = lib.hasInfix "default_config:" script;
        trustedProxiesSet = lib.hasInfix "trusted_proxies:" script;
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
  # Its own image's layout (configVolume above, /config) needs no override.
  # homeassistant/home-assistant is the project's own, older Docker Hub
  # name for the same image (still published, still maintained): the same
  # layout.
  import.alternatives = [ "docker.io/homeassistant/home-assistant" ];
}
