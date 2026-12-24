# Testing an Entry

This page is for checking a catalog entry before it ships: nixlab's own tests, and what to add for an entry in nixlab's own catalog.

## Testing an entry

nixlab's own tests show the whole path with a test-only entry (`tests/catalog/whoami.nix`, read through `extraCatalog`): its setting reaching both sides, both overrides, the warning, `volumes`, an entry overriding one of nixlab's by name, and its parity.

For an entry in nixlab, also add it to a `vm-catalog-*` test. It comes up, answers over HTTPS through the gateway, and again after a restart.

Then regenerate the docs: `nix run .#fix` (`docs/catalog.md` and the entry's own `docs/apps/<name>.md`).
