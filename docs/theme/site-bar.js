// The site bar's light/dark toggle (theme/header.hbs), the landing pages'
// one: it picks mdBook's Light or Navy theme through mdBook's own theme menu
// (which saves it as mdbook-theme), and saves it as the landing pages' "theme"
// too, so the whole site keeps one choice. Icons: Lucide's sun and moon (ISC).
(() => {
	const toggle = document.querySelector(".site-theme");
	if (!toggle) return;
	const icon = (d) => `<svg viewBox="0 0 24 24" aria-hidden="true">${d}</svg>`;
	const sun = icon('<circle cx="12" cy="12" r="4"/><path d="M12 2v2M12 20v2m-7.07-17.07 1.41 1.41m11.32 11.32 1.41 1.41M2 12h2m16 0h2M6.34 17.66l-1.41 1.41M19.07 4.93l-1.41 1.41"/>');
	const moon = icon('<path d="M12 3a6 6 0 0 0 9 9 9 9 0 1 1-9-9Z"/>');
	const dark = () => !document.documentElement.classList.contains("light");
	const show = () => (toggle.innerHTML = dark() ? sun : moon);
	const pick = (theme) => {
		document.getElementById("mdbook-theme-" + (theme === "dark" ? "navy" : "light"))?.click();
		try { localStorage.setItem("theme", theme); } catch {}
		show();
	};
	toggle.onclick = () => pick(dark() ? "light" : "dark");
	// Chosen on the landing pages, not here yet: follow it.
	try {
		const t = localStorage.getItem("theme");
		if (t && !localStorage.getItem("mdbook-theme") && (t === "dark") !== dark()) pick(t);
	} catch {}
	show();
})();
