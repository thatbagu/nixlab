# The catalog import contract, for Nextcloud (tests/generate/catalog-
# import.nix): a fixture laid out at its recognized image's own web root
# (the official nextcloud/helm chart's, its default Kubernetes side's
# layout: cat.importOf's own default settings pick it, kubernetesSide =
# "chart"), imported into its native volume, then Nextcloud started on it.
# Its files only: its database is PostgreSQL, a server, not a plain file
# in this volume (catalog/nextcloud.nix's import.database = "postgres",
# loaded its own way, meta.dbRestore - a separate volume, var-lib-
# postgresql, untouched here). PostgreSQL and PHP-FPM both up already
# (the fixture's just its own data, round-tripped) is why this still comes
# up with no database restore of its own: config.php (dbhost, dbname,
# ...) and the database it points at never change.
{
  lib,
  pkgs,
  mkVmLab,
  mkVmTest,
  vmNode,
  nativeSingle,
  soloMaster,
}:
(import ../generate/catalog-import.nix {
  inherit
    lib
    pkgs
    mkVmLab
    mkVmTest
    vmNode
    nativeSingle
    soloMaster
    ;
})
  {
    name = "nextcloud";
    volume = "var-lib-nextcloud";
    # Its own config, written at its first install (its instance id and
    # secret, both random): unique to this install, unlike a plain file
    # any fresh one would also have.
    marker = "config/config.php";
    # Still installed, not stuck in maintenance mode or pointed at a
    # database that doesn't match its files.
    check = { base, ... }: ''curl -fsS ${base}/status.php | grep -q '"installed":true' '';
  }
