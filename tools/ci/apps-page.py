# The Apps page's cards, from the catalog (the flake's catalog-site output,
# made from the catalog entries and nixlab's own core: their only source), as
# HTML on stdout. Used by tools/ci/build-site.sh, which copies the icons to
# apps/icons/.
#
#   python3 tools/ci/apps-page.py <catalog-site>/catalog.json
#
# Each entry, all of it declared by its own catalog data: name, title (its
# display name, or null: the name), kind ("app", your own catalog entries, or
# "core", a swappable provider of a core service or a fixed platform service:
# every lab runs some of these), category, description, homepage, guide and
# settings (docs pages, or null), icon (or null: its initial instead), and
# enable (the vars.nix line: an app's enable line, or the setting that picks
# or turns on a core entry), runtimes (apps), and for core entries
# alternatives (the other choices for that setting) and note (a condition).
# The page's filters (FACETS below) are some of these fields. Core entries
# come last ("Built in"), after the apps you'd add.
import html
import json
import re
import sys

apps = json.load(open(sys.argv[1], encoding="utf-8"))

# The page's filters: an entry's field, its label, and whether you pick one
# of its values or any number. site.js makes the Filters menu from this list
# and each field's values on the cards: a new filter is a line here.
FACETS = [
    {"key": "kind", "label": "Kind", "one": True},
    {"key": "category", "label": "Category", "one": False},
    {"key": "runtimes", "label": "Runs", "one": True},
    {"key": "tier", "label": "Tier", "one": True},
]


def values(a, key):
    v = a.get(key)
    return [] if v is None else v if isinstance(v, list) else [v]
e = lambda s: html.escape(str(s))


def enable(line):
    """The vars.nix line, highlighted like the landing page's example."""
    m = re.match(r"\s*([\w.-]+)\s*=\s*(.+?);\s*$", line)
    if not m:
        return e(line)
    return f'<span class="k">{e(m.group(1))}</span> = <span class="l">{e(m.group(2))}</span>;'


def card(a):
    title = a.get("title") or a["name"]
    rts = values(a, "runtimes")
    words = " ".join([a["name"], title, a["description"], *(v for f in FACETS for v in values(a, f["key"]))]).lower()
    facets = "".join(f' data-f-{f["key"]}="{e("|".join(values(a, f["key"])))}"' for f in FACETS)
    icon = (
        f'<img class="app-icon" src="apps/{e(a["icon"])}" alt="" width="44" height="44">'
        if a.get("icon")
        else f'<span class="app-icon app-initial" aria-hidden="true">{e(title[:1].upper())}</span>'
    )
    links = []
    if a.get("settings"):
        links.append(f'<a href="docs/{e(a["settings"])}">Settings</a>')
    if a.get("guide"):
        links.append(f'<a href="docs/{e(a["guide"])}">Guide</a>')
    if a.get("homepage"):
        links.append(f'<a href="{e(a["homepage"])}">Homepage</a>')
    # A core entry (a provider of a core service, or a fixed platform
    # service) shows how it's chosen instead of an enable line, and has no
    # runtimes of its own (it isn't an app you turn on).
    runtimes = "".join(f'<span class="runtime">{e(r)}</span>' for r in rts)
    code = f"<pre><code>{enable(a['enable'])}</code></pre>"
    # A core entry's other choices for the same setting, and any condition
    # on it, under its line.
    if a.get("alternatives"):
        code += f'<p class="app-choice">Alternatives: {e(", ".join(a["alternatives"]))}.</p>'
    if a.get("note"):
        code += f'<p class="app-choice">{e(a["note"])}</p>'
    return (
        f'\t<article class="app"{facets} data-search="{e(words)}">\n'
        f'\t\t<div class="app-head">{icon}<div><h3>{e(title)}</h3>'
        f'<span class="app-category">{e(a["category"])}</span></div></div>\n'
        f'\t\t<p>{e(a["description"])}</p>\n'
        f"\t\t{code}\n"
        f'\t\t<div class="app-foot">\n'
        f'\t\t\t<p class="app-links">{"".join(links)}</p>\n'
        + (f'\t\t\t<p class="runtimes">{runtimes}</p>\n' if runtimes else "")
        + "\t\t</div>\n\t</article>"
    )


# The App Catalog (apps.<name>.enable = true;) first, then Built in
# (nixlab's own core: a card per provider or platform service): what you'd
# add, then what a lab already runs. The Kind facet still filters either
# group's cards on their own.
core = [a for a in apps if a.get("kind") == "core"]
rest = [a for a in apps if a.get("kind") != "core"]
out = [f"<div class=\"apps\" data-facets='{e(json.dumps(FACETS))}'>"]
if rest:
    out.append('\t<h2 class="apps-kind">App Catalog</h2>')
    out.extend(card(a) for a in rest)
if core:
    out.append('\t<h2 class="apps-kind">Built in</h2>')
    out.extend(card(a) for a in core)
out.append("</div>")
print("\n".join(out))
