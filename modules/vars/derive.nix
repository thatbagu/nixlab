# What nixlab derives from your settings, the way the modules read it as
# `vars` (vars.layers.metallb, vars.vpn.serverIp, vars.exposure.of, ...):
# computed once by the settings' module evaluation (derived.nix) and carried
# by the typed settings (modules/vars: `vars._nixlab.derived`), which is what
# mkNixlab passes the modules as userVars.
userVars:
userVars._nixlab.derived
  or (throw "modules/vars/derive.nix needs the typed settings (modules/vars `vars`), not vars.nix as written")
