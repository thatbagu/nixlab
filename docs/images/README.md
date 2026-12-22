# nixlab's logo

- `logo.svg`: the logo the README and the docs use (in dark mode; `logo-light.svg` in light mode, through GitHub's `#gh-dark-mode-only` and `#gh-light-mode-only`, which the docs' theme follows too). Its lettering is converted to paths, so it looks the same everywhere, without the font.
- `logo-source.svg`: the same logo with the lettering as editable text (Inkscape). Edit this one, with the font below installed, then make `logo.svg` from it:

  ```sh
  inkscape logo-source.svg --export-text-to-path --export-plain-svg --export-filename=logo.svg
  ```

- `logo-light.svg`: the logo in Catppuccin Latte's colors (but the face: Latte has no pale yellow), for the website's light theme: `sed -e 's/#fab387/#fe640b/g' -e 's/#89b4fa/#1e66f5/g' logo.svg > logo-light.svg`.
- `favicon.svg`: the logo for browser tabs: its head, all in the lines' peach, and its tail in the lettering's blue; no lettering, arms, ears or face: Mocha's colors in a dark browser, Latte's in a light one. The docs' tab icon is a copy, `../theme/favicon.svg`, with `../theme/favicon.png` made from it: `magick -background none -density 300 favicon.svg -resize 32x32 ../theme/favicon.png`.
- `fonts/DarumadropOne-Regular.ttf`: the lettering's font, [Darumadrop One](https://github.com/ManiackersDesign/darumadrop), under the SIL Open Font License 1.1 (`fonts/OFL.txt`).

Colors (Catppuccin Mocha): face `#f9e2af`, lines `#fab387`, lettering `#89b4fa`. In Latte: face the same, lines `#fe640b`, lettering `#1e66f5`.
