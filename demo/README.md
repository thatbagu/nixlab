# nixlab's demo lab -- do not reuse any of this for a real lab

This is `sh nixlab.sh try`'s lab (docs: [Try it](../docs/getting-started.md#try-it)): a
throwaway copy nixlab makes for you to edit during the tour, not a
starting point for your own homelab.

- **`age-key.txt` is a public, throwaway age key.** Everyone who runs
  `sh nixlab.sh try` gets the exact same one (it's the same key
  `tests/vm` uses for its own fixtures). Never use it, or a lab encrypted
  for it, for anything real.
- **`secrets.yaml` and `secrets/k8s/` hold fake values, encrypted for that
  key**, for the same reason: the demo's throwaway apps need *some*
  values, not real ones.
- **`vars.nix`'s `domain` and `gitRepository` only point at this demo**
  (`demo/flake.nix` refuses to build otherwise): a reused `demo/`
  directory can't accidentally become a real lab's config while still
  carrying this key around.

Starting a real lab: `sh nixlab.sh new mylab` (the template, with
placeholders for you to fill in, not this demo's fixtures).
