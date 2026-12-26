# The landing page's vars.nix example (docs/site/index.html's hero, "#
# vars.nix"): extracted straight from the page (its highlighting spans and
# HTML entities stripped, nothing hand-copied here) and typed the way a
# lab's vars.nix is (modules/vars, through typeVars: tests/labs/
# settings.nix), so a renamed or misspelled setting, or a fired assertion,
# fails here instead of only in a visitor's own repo. username,
# clusterSshKey and gitRepository aren't in the hero (there's no room, and
# they're not settings-naming questions): added here the way the test
# labs' own baseVars adds username and clusterSshKey over the template
# (tests/labs/base.nix), so the example is still a complete vars.nix once
# typed.
{
  lib,
  typeVars,
  expect,
  is,
}:

let
  html = builtins.readFile ../../docs/site/index.html;
  # The hero's code block starts right after this comment (its own
  # highlighting span): the page's one "# vars.nix" example.
  anchor = ''<span class="c"># vars.nix</span>'';
  afterAnchor = lib.drop 1 (lib.splitString anchor html);
  found = builtins.length afterAnchor;
  closing = "</code></pre>";
  rawExample = "# vars.nix" + lib.elemAt (lib.splitString closing (lib.elemAt afterAnchor 0)) 0;
  # Every <span class="..."> and </span> (any class: the page's own
  # highlighting, not this test's business), stripped.
  unspanned = lib.concatStrings (
    lib.filter builtins.isString (builtins.split "</?span[^>]*>" rawExample)
  );
  # The handful of HTML entities the page could use inside the block
  # (&amp; last: the others are only ever written as their own escape, never
  # produced by unescaping &amp; first).
  decoded =
    lib.replaceStrings [ "&lt;" "&gt;" "&quot;" "&#39;" "&apos;" "&amp;" ] [ "<" ">" "\"" "'" "'" "&" ]
      unspanned;
  exampleFile = builtins.toFile "landing-example-vars.nix" decoded;
  # A safe boolean: evaluates `expr` without taking the whole test down with
  # it if something in the page or the settings it names throws instead of
  # just refusing cleanly.
  safe =
    expr:
    let
      r = builtins.tryEval expr;
    in
    r.success && r.value;
  exampleVars = import exampleFile;
  # username, clusterSshKey and gitRepository: every vars.nix needs them
  # (modules/vars/options.nix, no default for any of the three), but the
  # hero has no room to show them. ci-test and the template's own
  # placeholder form (template/vars.nix), not anything the page says.
  vars = {
    username = "ci";
    clusterSshKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl ci-test";
    gitRepository = "https://github.com/ci-test/nixlab.git";
  }
  // exampleVars;
  typed = typeVars { inherit vars; };
  isMistake = w: lib.hasInfix "isn't a nixlab setting" w;
in
{
  landing-example = expect "landing-example" [
    (is (
      found == 1
    ) "docs/site/index.html has exactly one \"# vars.nix\" hero example (found ${toString found})")
    (is (safe (builtins.isAttrs exampleVars)) "the hero's vars.nix example (spans and entities stripped) parses as Nix")
    (is (safe (typed.check true)) "the hero's vars.nix example type-checks against nixlab's settings (no unknown or mistyped setting)")
    (is (safe (
      typed.vars._nixlab.derived.errors == [ ]
    )) "no assertion fires on the hero's vars.nix example")
    (is (safe (
      !lib.any isMistake typed.warnings
    )) "every setting the hero's vars.nix example sets is a real nixlab setting")
  ];
}
