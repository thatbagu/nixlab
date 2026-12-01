# The commands for the secrets' keys: replacing the age key, and giving the
# cluster its own.
{
  baseVars,
  mkTools,
  pkgs,
  testLib,
  tools,
}:

{
  # Replacing the age key (two steps; the old one goes only once pushed).
  tool-rekey = import ../rekey.nix {
    inherit pkgs testLib;
    tools = {
      inherit (tools) init secrets;
      inherit ((mkTools { vars = baseVars; })) rekey;
    };
  };

  # An existing lab's migration to the cluster's own age key.
  tool-split-key = import ../split-key.nix {
    inherit pkgs testLib;
    inherit (tools) secrets;
  };
}
