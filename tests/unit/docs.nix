# Generated documentation (docs/cli.md, docs/catalog.md, docs/options/) and
# that the pages in docs/ match it.
{
  catalogPage,
  cliReferencePage,
  pkgs,
}:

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
  # docs/options/ matches the typed settings (modules/vars/options.nix).
  options-doc = pkgs.runCommand "options-doc" { } ''
    diff -ru ${../../docs/options} ${import ../../modules/vars/doc.nix { inherit pkgs; }} \
      || { echo "docs/options/ is out of date: run \`nix run .#fix\`"; exit 1; }
    touch $out
  '';

}
