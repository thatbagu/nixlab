// Icons: Lucide (ISC).
const icon = (d) => `<svg viewBox="0 0 24 24" aria-hidden="true">${d}</svg>`;
const copyIcon = icon('<rect width="14" height="14" x="8" y="8" rx="2" ry="2"/><path d="M4 16c-1.1 0-2-.9-2-2V4c0-1.1.9-2 2-2h10c1.1 0 2 .9 2 2"/>');
const checkIcon = icon('<path d="M20 6 9 17l-5-5"/>');
// The light/dark toggle: shows the theme it switches to (Lucide's sun and moon).
const sun = icon('<circle cx="12" cy="12" r="4"/><path d="M12 2v2M12 20v2m-7.07-17.07 1.41 1.41m11.32 11.32 1.41 1.41M2 12h2m16 0h2M6.34 17.66l-1.41 1.41M19.07 4.93l-1.41 1.41"/>');
const moon = icon('<path d="M12 3a6 6 0 0 0 9 9 9 9 0 1 1-9-9Z"/>');
const root = document.documentElement;
const dark = () => (root.dataset.theme || (matchMedia("(prefers-color-scheme: dark)").matches ? "dark" : "light")) === "dark";
const toggle = document.querySelector(".theme");
const showToggle = () => (toggle.innerHTML = dark() ? sun : moon);
toggle.onclick = () => {
	root.dataset.theme = dark() ? "light" : "dark";
	try {
		localStorage.setItem("theme", root.dataset.theme);
		// The docs' too (mdBook's Light and Navy themes), one choice for the site.
		localStorage.setItem("mdbook-theme", root.dataset.theme === "dark" ? "navy" : "light");
	} catch {}
	showToggle();
};
showToggle();

// A copy button on every code block.
for (const pre of document.querySelectorAll("pre")) {
	const b = document.createElement("button");
	b.className = "copy";
	b.title = "Copy";
	b.setAttribute("aria-label", "Copy");
	b.innerHTML = copyIcon;
	b.onclick = async () => {
		await navigator.clipboard.writeText(pre.querySelector("code").innerText);
		b.innerHTML = checkIcon;
		setTimeout(() => (b.innerHTML = copyIcon), 1500);
	};
	// In a box around the code, not in it: the code scrolls sideways on a
	// narrow screen, and the button would scroll away with it.
	const box = document.createElement("div");
	box.className = "code";
	pre.before(box);
	box.append(pre, b);
}

// The roadmap's tabs (About): all stages, or one. Made from the stages'
// own headings, so a new stage gets its tab.
const roadmap = document.querySelector(".roadmap");
if (roadmap) {
	const stages = [...roadmap.querySelectorAll(".stage")];
	const tabs = document.createElement("div");
	tabs.className = "roadmap-tabs";
	const show = (pick) => {
		for (const s of stages) s.hidden = pick !== null && s !== pick;
		for (const t of tabs.children) t.setAttribute("aria-pressed", t.stage === pick);
	};
	for (const stage of [null, ...stages]) {
		const t = document.createElement("button");
		t.type = "button";
		t.textContent = stage ? stage.querySelector("h3").textContent : "All";
		t.stage = stage;
		t.onclick = () => show(stage);
		tabs.append(t);
	}
	roadmap.before(tabs);
	show(null);
}

// The Apps page's search and Filters menu. The filters are the page's own
// list (data-facets: a field, its label, one value or any number), their
// values the cards' (data-f-<field>), so a new filter or value needs nothing
// here. In the menu, picked values of a filter add up (any of them), or are
// one choice; filters and the search narrow each other. What's picked shows
// as chips under the search, each one removable.
const apps = document.querySelector(".apps");
if (apps) {
	const cards = [...apps.querySelectorAll(".app")];
	const valuesOf = (c, key) => (c.dataset["f" + key[0].toUpperCase() + key.slice(1)] ?? "").split("|").filter(Boolean);
	const facets = JSON.parse(apps.dataset.facets || "[]").map((f) => ({ ...f, picked: new Set() }));

	const bar = document.createElement("div");
	bar.className = "apps-filters";
	const search = document.createElement("input");
	search.type = "search";
	search.placeholder = "Search apps";
	search.setAttribute("aria-label", "Search apps");
	const menu = document.createElement("details");
	menu.className = "apps-menu";
	const summary = document.createElement("summary");
	menu.append(summary);
	const panel = document.createElement("div");
	panel.className = "apps-panel";
	menu.append(panel);
	const chips = document.createElement("div");
	chips.className = "apps-chips";
	const empty = document.createElement("p");
	empty.className = "apps-empty";
	empty.textContent = "No app matches.";

	const pick = (f, v) => {
		if (v === null) f.picked.clear();
		else if (f.one) {
			const was = f.picked.has(v);
			f.picked.clear();
			if (!was) f.picked.add(v);
		} else if (!f.picked.delete(v)) f.picked.add(v);
		filter();
	};
	const filter = () => {
		const q = search.value.trim().toLowerCase();
		let shown = 0;
		for (const c of cards) {
			c.hidden =
				facets.some((f) => f.picked.size > 0 && !valuesOf(c, f.key).some((v) => f.picked.has(v))) ||
				(q && !c.dataset.search.includes(q));
			if (!c.hidden) shown++;
		}
		empty.hidden = shown > 0;
		let n = 0;
		chips.replaceChildren();
		for (const f of facets) {
			for (const b of f.el.querySelectorAll("button"))
				b.setAttribute("aria-pressed", b.value === "" ? f.picked.size === 0 : f.picked.has(b.value));
			for (const v of f.picked) {
				n++;
				const chip = document.createElement("button");
				chip.type = "button";
				chip.className = "apps-chip";
				chip.textContent = `${f.label}: ${v} ×`;
				chip.setAttribute("aria-label", `Remove ${f.label}: ${v}`);
				chip.onclick = () => pick(f, v);
				chips.append(chip);
			}
		}
		if (n) {
			const clear = document.createElement("button");
			clear.type = "button";
			clear.className = "apps-clear";
			clear.textContent = "Clear all";
			clear.onclick = () => { for (const f of facets) f.picked.clear(); filter(); };
			chips.append(clear);
		}
		chips.hidden = n === 0;
		summary.textContent = n ? `Filters · ${n}` : "Filters";
	};

	for (const f of facets) {
		f.el = document.createElement("div");
		f.el.className = "apps-row";
		f.el.setAttribute("role", "group");
		f.el.setAttribute("aria-label", f.label);
		const label = document.createElement("span");
		label.className = "apps-row-label";
		label.textContent = f.label;
		f.el.append(label);
		for (const v of ["", ...new Set(cards.flatMap((c) => valuesOf(c, f.key)))]) {
			const b = document.createElement("button");
			b.type = "button";
			b.value = v;
			b.textContent = v || "All";
			b.onclick = () => pick(f, v || null);
			f.el.append(b);
		}
		panel.append(f.el);
	}
	// The menu closes on a click outside it, or Escape.
	document.addEventListener("click", (ev) => { if (!menu.contains(ev.target)) menu.open = false; });
	menu.addEventListener("keydown", (ev) => { if (ev.key === "Escape") { menu.open = false; summary.focus(); } });

	search.oninput = filter;
	const top = document.createElement("div");
	top.className = "apps-top";
	top.append(search, menu);
	bar.append(top, chips);
	apps.before(bar);
	apps.after(empty);
	filter();
}
