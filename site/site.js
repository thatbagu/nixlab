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
