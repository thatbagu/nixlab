# Generated documentation (docs/cli.md, docs/catalog.md, docs/alerts.md,
# docs/options/) and that the pages in docs/ match it.
{
  catalogPage,
  cliReferencePage,
  pkgs,
}:

let
  # docs/alerts.md, generated from the alert rules
  # (modules/core/monitoring/alerts-page.nix, which fails on an alert
  # without the annotations it needs, naming it and its file).
  alertsPage = pkgs.writeText "alerts.md" (
    import ../../modules/core/monitoring/alerts-page.nix { inherit (pkgs) lib; }
  );
  # docs/options/, from the typed settings (modules/vars/doc.nix).
  optionsPages = import ../../modules/vars/doc.nix {
    inherit pkgs;
    nixlab = import ../../lib { inherit (pkgs) lib; };
  };
in
{
  # docs/cli.md, generated from the commands (tools/cli.nix): every node
  # command shows with per-app backups and Longhorn backups on.
  cli-reference = cliReferencePage;
  # The page in docs/ is that one (`nix run .#fix` regenerates it).
  cli-docs = pkgs.runCommand "cli-docs" { } ''
    diff -u ${../../docs/cli.md} ${cliReferencePage} || { echo "docs/cli.md is out of date: run \`nix run .#fix\`"; exit 1; }
    touch $out
  '';
  # docs/catalog.md, generated from catalog/ (catalog/_page.nix).
  catalog-reference = catalogPage;
  catalog-docs = pkgs.runCommand "catalog-docs" { } ''
    diff -u ${../../docs/catalog.md} ${catalogPage} || { echo "docs/catalog.md is out of date: run \`nix run .#fix\`"; exit 1; }
    touch $out
  '';
  # docs/alerts.md, from the alert rules.
  alerts-reference = alertsPage;
  alerts-docs = pkgs.runCommand "alerts-docs" { } ''
    diff -u ${../../docs/alerts.md} ${alertsPage} || { echo "docs/alerts.md is out of date: run \`nix run .#fix\`"; exit 1; }
    touch $out
  '';
  # docs/options/ matches the typed settings (modules/vars/options.nix).
  options-doc = pkgs.runCommand "options-doc" { } ''
    diff -ru ${../../docs/options} ${optionsPages} \
      || { echo "docs/options/ is out of date: run \`nix run .#fix\`"; exit 1; }
    touch $out
  '';

}
