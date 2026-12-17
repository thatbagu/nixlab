{
  lib,
  username,
  userVars,
  ...
}:

let
  vars = userVars;
in
{
  nix = {
    settings.auto-optimise-store = true;
    settings.allowed-users = [ "${username}" ];
    # Upgrades from your binary cache (vars.nix binaryCache), where CI pushed them.
    settings.substituters = lib.mkIf (vars.binaryCache.url != "") [ vars.binaryCache.url ];
    settings.trusted-public-keys = lib.mkIf (vars.binaryCache.url != "") [
      vars.binaryCache.publicKey
    ];
    gc = {
      automatic = true;
      dates = "weekly";
      # Two weeks of generations: the previous one is always there to boot
      # back into (docs: Updates), which --delete-old would remove weekly.
      options = "--delete-older-than 14d";
    };
    extraOptions = ''
      experimental-features = nix-command flakes
      keep-outputs = true
      keep-derivations = true
      trusted-users = root ${username}
    '';
  };
}
