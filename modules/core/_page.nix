# docs/interfaces.md, generated from the interfaces' own docs fields
# (modules/core/{dns,status,gateway,vpn,monitoring}/default.nix and
# modules/k8s/backends/{gitops,network}/default.nix: `docs = { summary;
# switch = { kind; how; test ? null; }; }`). Tested by tests/unit/docs.nix,
# which checks the page is up to date.
{
  lib,
  # nixlab.interfaces (lib/default.nix): the one place allowed to load
  # them, since a module can't reach from here into modules/ itself
  # (tests/unit/repo.nix no-cross-imports).
  interfaces,
}:

let
  row =
    name:
    let
      d = interfaces.docsOf name;
      impls = interfaces.implementationsOf name;
    in
    "| ${name} | ${d.summary} | ${lib.concatStringsSep ", " impls} | ${d.switch.kind} | ${d.switch.how} | ${
      if d.switch.test == null then "—" else "`${d.switch.test}`"
    } |";
in
''
  <!-- Generated from the interfaces' own docs fields by
       modules/core/_page.nix: don't edit by hand.
       Regenerate: nix build .#checks.x86_64-linux.interfaces-reference -o result && cp result docs/interfaces.md -->
  # Interfaces Reference

  One row per interface ([Choosing the Core](./choices.md) has the trade-offs and defaults).

  | Interface | What it is | Implementations | Switch | How | Test |
  |---|---|---|---|---|---|
  ${lib.concatMapStringsSep "\n" row (lib.attrNames interfaces.files)}
''
