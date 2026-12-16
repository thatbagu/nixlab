# docs/interfaces.md, generated from the interfaces' own docs fields
# (modules/core/{dns,status,gateway,vpn,monitoring}/default.nix and
# modules/k8s/backends/{gitops,network}/default.nix: `docs = { summary;
# switch = { kind; how; test ? null; }; }`, lib/interfaces.nix). Tested by
# tests/unit/docs.nix, which checks the page is up to date.
{ lib }:

let
  iface = import ../../lib/interfaces.nix { inherit lib; };

  row =
    name:
    let
      d = iface.docsOf name;
      impls = iface.implementationsOf name;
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
  ${lib.concatMapStringsSep "\n" row (lib.attrNames iface.files)}
''
