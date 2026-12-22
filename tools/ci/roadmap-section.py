# The About page's roadmap, from docs/roadmap.md (its only source), as HTML
# on stdout. Used by tools/ci/build-site.sh.
#
#   python3 tools/ci/roadmap-section.py docs/roadmap.md
#
# What it reads from the page: each "## " heading is a stage (a column),
# "### " headings inside one are groups, and each "- **Lead.** rest" bullet
# is an item (a <details>: the lead to click, the rest under it). A stage's
# own paragraph is its note. A "## " section without bullets (asking for
# something) goes under the stages. What comes before the first "## " is the
# page's own introduction, and stays on the page.
import html
import re
import sys

text = open(sys.argv[1], encoding="utf-8").read()


def inline(s):
    """Markdown's inline bits the roadmap uses, as HTML."""
    s = html.escape(s, quote=False)
    s = re.sub(r"\*\*(.+?)\*\*", r"<b>\1</b>", s)
    s = re.sub(r"`([^`]+)`", r"<code>\1</code>", s)

    def link(m):
        href = m.group(2)
        # Another docs page: the site has the docs under docs/.
        if not re.match(r"[a-z]+:", href):
            href = "docs/" + re.sub(r"\.md(#|$)", r".html\1", href.removeprefix("./"))
        return f'<a href="{html.escape(href)}">{m.group(1)}</a>'

    return re.sub(r"\[([^\]]+)\]\(([^)]+)\)", link, s)


def sentence(s):
    """A note ending in a colon (it led into a list) ends as a sentence."""
    return re.sub(r":\s*$", ".", s.strip())


sections = re.split(r"^## ", text, flags=re.M)[1:]
stages, asks = [], []
for section in sections:
    title, _, body = section.partition("\n")
    blocks = []  # (group or None, note, items)
    group, note, items = None, [], []
    for line in body.splitlines():
        if line.startswith("### "):
            if note or items or group:
                blocks.append((group, note, items))
            group, note, items = line[4:].strip(), [], []
        elif m := re.match(r"- \*\*(.+?)\*\*\s*(.*)", line):
            rest = m.group(2)
            # "**Size:** one machine…" or "**Over time,** picked…": the rest
            # is a sentence of its own under the lead.
            items.append((m.group(1).rstrip(".:,"), rest[:1].upper() + rest[1:]))
        elif line.strip():
            note.append(line.strip())
    blocks.append((group, note, items))
    if any(b[2] for b in blocks):
        stages.append((title.strip(), blocks))
    else:
        asks.append(" ".join(n for b in blocks for n in b[1]))

out = ['<div class="roadmap">']
for title, blocks in stages:
    out.append(f'\t<section class="stage">\n\t\t<h3>{inline(title)}</h3>')
    for group, note, items in blocks:
        if group:
            out.append(f"\t\t<h4>{inline(group)}</h4>")
        if note:
            out.append(f'\t\t<p class="note">{inline(sentence(" ".join(note)))}</p>')
        for lead, rest in items:
            if rest:
                out.append(f"\t\t<details><summary>{inline(lead)}</summary><p>{inline(rest)}</p></details>")
            else:
                out.append(f'\t\t<p class="item">{inline(lead)}</p>')
    out.append("\t</section>")
out.append("</div>")
out += [f'<p class="roadmap-ask">{inline(a)}</p>' for a in asks]
print("\n".join(out))
