# The Apps page's cards, from the catalog (the flake's catalog-site output,
# made from the catalog entries: their only source), as HTML on stdout.
# Used by tools/ci/build-site.sh, which copies the icons to apps/icons/.
#
#   python3 tools/ci/apps-page.py <catalog-site>/catalog.json
#
# Each entry, all of it declared by the app's own catalog entry: name, title
# (its display name, or null: the name), category, description, homepage,
# guide and settings (docs pages, or null), enable (its vars.nix line), icon
# (or null: its initial instead), runtimes. The page's filters (FACETS
# below) are some of these fields.
import html
import json
import re
import sys

apps = json.load(open(sys.argv[1], encoding="utf-8"))

# The page's filters: an entry's field, its label, and whether you pick one
# of its values or any number. site.js makes the Filters menu from this list
# and each field's values on the cards: a new filter is a line here.
FACETS = [
    {"key": "category", "label": "Category", "one": False},
    {"key": "runtimes", "label": "Runs", "one": True},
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


out = [f"<div class=\"apps\" data-facets='{e(json.dumps(FACETS))}'>"]
for a in apps:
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
    runtimes = "".join(f'<span class="runtime">{e(r)}</span>' for r in rts)
    out.append(
        f'\t<article class="app"{facets} data-search="{e(words)}">\n'
        f'\t\t<div class="app-head">{icon}<div><h3>{e(title)}</h3>'
        f'<span class="app-category">{e(a["category"])}</span></div></div>\n'
        f'\t\t<p>{e(a["description"])}</p>\n'
        f"\t\t<pre><code>{enable(a['enable'])}</code></pre>\n"
        f'\t\t<div class="app-foot">\n'
        f'\t\t\t<p class="app-links">{"".join(links)}</p>\n'
        + (f'\t\t\t<p class="runtimes">{runtimes}</p>\n' if runtimes else "")
        + "\t\t</div>\n\t</article>"
    )
out.append("</div>")
print("\n".join(out))
