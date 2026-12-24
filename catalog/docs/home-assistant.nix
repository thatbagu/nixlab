# Home Assistant's prose, merged into catalog/home-assistant.nix's
# meta.docs by the catalog loader (lib/catalog.nix): never in the entry
# itself (it's hashed into its NixOS image's tag). docs/catalog-entries.md,
# "Docs for your entry".
{
  firstSteps = [
    "`apps.home-assistant.enable = true;` brings it up at `https://home-assistant.<domain>`."
    "Finish its own setup wizard on first visit: its owner account, your home's name and location. nixlab doesn't configure Home Assistant itself, only runs it and trusts the gateway's address for it."
    "Add your devices and integrations from its own UI: nixlab doesn't set any up for you."
  ];
  notes = [
    "Local device discovery (mDNS/SSDP, Bluetooth, a USB Zigbee/Z-Wave stick) wants the host's own network: natively it already has it; on Kubernetes it's an ordinary pod, so discovery is limited unless you give it the host's network and devices yourself (see `apps.home-assistant.kubernetes` in catalog/home-assistant.nix)."
    "A login in front of it (`apps.home-assistant.auth = true`) protects its web UI, but breaks its mobile Companion app: the app talks to its API directly, which a forward-auth login page can't answer."
  ];
}
