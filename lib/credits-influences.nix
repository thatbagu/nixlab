# Non-dependency credits: ideas and patterns nixlab's own design draws on,
# not pinned anywhere (flake.lock, pins/default.nix, a catalog entry's
# meta.homepage), so lib/build/credits-page.nix can't derive them the way
# it derives Foundations, Platform and Catalog apps. Read by that file for
# its "Ideas and patterns" section: one { name; url; what; } per idea. A
# future credit of this kind is a new entry here, not a hand edit of
# docs/credits.md.
[
  {
    name = "the dendritic pattern";
    url = "https://github.com/mightyiam/dendritic";
    what = "one top-level module evaluation, where every file is a module: see docs/architecture-direction.md";
  }
  {
    name = "import-tree";
    url = "https://github.com/vic/import-tree";
    what = "auto-importing every file into that evaluation, the pattern's own suggested library";
  }
]
