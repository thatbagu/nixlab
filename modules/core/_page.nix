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
  # nixlab.strings.mdCell (lib/helpers/strings.nix), for the same reason.
  strings,
}:

let
  testOf = s: if s.test or null == null then "—" else "`${s.test}`";
  # An interface's row, and its second axis' (docs.provider: the lab's
  # DNS' providers) after it.
  row =
    name:
    let
      d = interfaces.docsOf name;
      impls = interfaces.implementationsOf name;
      p = d.provider or null;
    in
    "| ${name} | ${strings.mdCell d.summary} | ${lib.concatStringsSep ", " impls} | ${d.switch.kind} | ${d.switch.how} | ${testOf d.switch} |"
    +
      lib.optionalString (p != null)
        "\n| ${name} (${p.setting}) | ${strings.mdCell p.summary} | ${lib.concatStringsSep ", " (interfaces.providersOf name)} | ${p.switch.kind} | ${p.switch.how} | ${testOf p.switch} |";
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
