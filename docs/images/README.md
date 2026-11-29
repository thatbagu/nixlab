# nixlab's logo

- `logo.svg`: the logo the README and the docs use. Its lettering is converted to paths, so it looks the same everywhere, without the font.
- `logo-source.svg`: the same logo with the lettering as editable text (Inkscape). Edit this one, with the font below installed, then make `logo.svg` from it:

  ```sh
  inkscape logo-source.svg --export-text-to-path --export-plain-svg --export-filename=logo.svg
  ```

- `fonts/DarumadropOne-Regular.ttf`: the lettering's font, [Darumadrop One](https://github.com/ManiackersDesign/darumadrop), under the SIL Open Font License 1.1 (`fonts/OFL.txt`).

Colors (Catppuccin Mocha): face `#f9e2af`, lines `#fab387`, lettering `#89b4fa`.
