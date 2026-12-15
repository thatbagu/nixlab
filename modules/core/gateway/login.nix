# The login in front of apps with auth = true, the same on both runtimes:
# at login.<domain>, as reachable as the most reachable app it guards
# (exposures: theirs): public once one is, else lan.
{ lib }:

{
  host = derived: "login.${derived.domain}";
  exposure = exposures: if lib.elem "public" exposures then "public" else "lan";
}
