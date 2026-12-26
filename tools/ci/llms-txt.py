# llms.txt and llms-full.txt for the website (https://llmstxt.org), built
# from docs/SUMMARY.md (its only source: no hand-kept list of pages). Used by
# tools/ci/build-site.sh.
#
#   python3 tools/ci/llms-txt.py <docs-dir> <out-dir> <base-url>
#
# Writes <out-dir>/llms.txt and <out-dir>/llms-full.txt. llms.txt: an H1
# (docs/README.md's own heading), a blockquote summary (docs/book.toml's
# description), then one section per SUMMARY.md "# " part, each a list of
# its pages with a one-line description taken from that page's first
# paragraph (comments, anchors and the heading itself skipped). llms-full.txt:
# every page's own markdown, concatenated in the same order.
import html
import re
import sys

docs_dir, out_dir, base_url = sys.argv[1], sys.argv[2], sys.argv[3].rstrip("/")
base_url = f"{base_url}/docs"


def read(relpath):
    with open(f"{docs_dir}/{relpath}", encoding="utf-8") as f:
        return f.read()


def plain(s):
    """Markdown's inline bits, as plain text (images dropped, links and
    emphasis unwrapped to their text)."""
    s = re.sub(r"!\[[^\]]*\]\([^)]*\)", "", s)
    s = re.sub(r"\[([^\]]+)\]\([^)]*\)", r"\1", s)
    s = re.sub(r"(\*\*|__)(.+?)\1", r"\2", s)
    s = re.sub(r"(\*|_)(.+?)\1", r"\2", s)
    s = re.sub(r"`([^`]+)`", r"\1", s)
    return html.unescape(re.sub(r"\s+", " ", s).strip())


def first_paragraph(text):
    """The first paragraph after the first `# ` heading: comment lines and
    bare HTML tags (anchors, generated-file notices) don't count, and a
    blockquote's `>` markers are dropped. A page with no paragraph before
    its first subheading (it goes straight into sections) has none."""
    text = re.sub(r"<!--.*?-->", "", text, flags=re.S)
    lines = text.splitlines()
    i = 0
    while i < len(lines) and not lines[i].startswith("# "):
        i += 1
    i += 1  # past the heading itself
    para = []
    for line in lines[i:]:
        stripped = re.sub(r"^(>\s?)+", "", line).strip()
        if not stripped or re.fullmatch(r"<[^>]+>", stripped):
            if para:
                break
            continue
        if stripped.startswith("#"):
            return ""  # straight into a subsection: no intro paragraph
        para.append(stripped)
    return plain(" ".join(para))


def url_for(href):
    return f"{base_url}/{href.removeprefix('./')}"


# --- SUMMARY.md: part headings ("# ") and their pages ([title](./page.md)) -
summary = read("SUMMARY.md")
sections = []  # [(part title, [(title, href)])]
current = None
home = None
for line in summary.splitlines():
    if line.strip().startswith("<!--"):
        continue
    if m := re.match(r"^#\s+(.+?)\s*$", line):
        current = (m.group(1), [])
        sections.append(current)
    elif m := re.match(r"^\s*-\s*\[([^\]]+)\]\(([^)]+)\)\s*$", line):
        title, href = m.group(1), m.group(2)
        if not href.endswith(".md"):
            continue
        if current is None:
            home = (title, href)
        else:
            current[1].append((title, href))

# --- the H1 and summary: docs/README.md and docs/book.toml --------------
project = "nixlab"
if m := re.search(r"^#\s+(.+?)\s*$", read("README.md"), re.M):
    project = m.group(1)
summary_line = ""
book_toml = read("book.toml")
if m := re.search(r'^\s*description\s*=\s*"(.*)"\s*$', book_toml, re.M):
    summary_line = m.group(1)

# --- llms.txt -------------------------------------------------------------
out = [f"# {project}", "", f"> {summary_line}", ""]
seen = set()
for i, (part, pages) in enumerate(sections):
    out.append(f"## {part}")
    out.append("")
    entries = ([home] if i == 0 and home else []) + pages
    for title, href in entries:
        if href in seen:
            continue
        seen.add(href)
        desc = first_paragraph(read(href.removeprefix("./")))
        line = f"- [{title}]({url_for(href)})"
        if desc:
            line += f": {desc}"
        out.append(line)
    out.append("")
with open(f"{out_dir}/llms.txt", "w", encoding="utf-8") as f:
    f.write("\n".join(out).rstrip() + "\n")

# --- llms-full.txt: every page's own markdown, same order -----------------
full = [f"# {project}", "", f"> {summary_line}", ""]
seen = set()
entries = ([home] if home else []) + [p for _, pages in sections for p in pages]
for title, href in entries:
    if href in seen:
        continue
    seen.add(href)
    full.append(f"<!-- {href.removeprefix('./')} -->")
    full.append(read(href.removeprefix("./")).rstrip())
    full.append("")
with open(f"{out_dir}/llms-full.txt", "w", encoding="utf-8") as f:
    f.write("\n".join(full).rstrip() + "\n")
