# Generated documentation (docs/cli.md, docs/catalog.md, docs/options/) and
# that the pages in docs/ match it.
{
  catalogPage,
  cliReferencePage,
  pkgs,
}:

{
  # docs/cli.md, generated from the commands (tools/cli.nix): every node
  # command shows with per-app backups, Longhorn backups and Nextcloud on.
  cli-reference = cliReferencePage;
  # The page in docs/ is that one (regenerate: see its first lines).
  cli-docs = pkgs.runCommand "cli-docs" { } ''
    diff -u ${../../docs/cli.md} ${cliReferencePage} || { echo "docs/cli.md is out of date: nix build .#checks.x86_64-linux.cli-reference -o result && cp result docs/cli.md"; exit 1; }
    touch $out
  '';
  # docs/catalog.md, generated from catalog/ (catalog/page.nix).
  catalog-reference = catalogPage;
  catalog-docs = pkgs.runCommand "catalog-docs" { } ''
    diff -u ${../../docs/catalog.md} ${catalogPage} || { echo "docs/catalog.md is out of date: nix build .#checks.x86_64-linux.catalog-reference -o result && cp result docs/catalog.md"; exit 1; }
    touch $out
  '';
  # docs/options/ matches the typed settings (modules/vars/options.nix).
  options-doc = pkgs.runCommand "options-doc" { } ''
    diff -ru ${../../docs/options} ${import ../../modules/vars/doc.nix { inherit pkgs; }} \
      || { echo "docs/options/ is out of date: rm -r docs/options && cp -r \"\$(nix build --print-out-paths .#options-doc)\" docs/options && chmod -R u+w docs/options"; exit 1; }
    touch $out
  '';

}
