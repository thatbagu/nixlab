# AI usage disclosure

nixlab is developed with substantial help from generative AI. This file is the project-level summary; the per-commit record is in git.

- **Tool and model:** [Claude Code](https://claude.com/claude-code) with Claude Opus 5.5 (Anthropic). The commit history records no other generative AI tools.
- **Extent:** as of 2026-11-29, 265 of the 335 non-merge commits on `main` (about 79%) were written with it, including code (NixOS and Kubernetes modules, the `nixlab` tools, tests), documentation (this file too) and commit messages. Of the other 70, 30 are Renovate's dependency updates and 40 are the maintainer's commits without the trailer.
- **Human responsibility:** the AI works from the maintainer's instructions; the maintainer decides what is built and merged, and is responsible for it. Changes land through pull requests and are checked by CI: evaluation and full builds of every node, rendered manifests, and VM tests that boot real clusters.
- **Per-commit provenance:** AI-assisted commits carry a machine-readable trailer naming the model, `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`. The record lives in the repository itself, not on a third-party platform; prompts and session logs aren't published. To list them:

  ```sh
  git log --no-merges --grep='^Co-Authored-By: Claude' --format='%h %ad %s' --date=short
  ```

- **Licensing:** Anthropic's terms place no restrictions on Claude's output that conflict with the MIT license. nixlab doesn't knowingly include third-party code; its dependencies are pinned flake inputs, charts and images, used under their own licenses rather than copied in. If you find code that looks like it reproduces third-party material, please [open an issue](https://github.com/thatbagu/nixlab/issues).
- **Contributions:** AI-assisted contributions are welcome, under the rules in [CONTRIBUTING.md](CONTRIBUTING.md#use-of-generative-ai): disclose it per commit, and understand and stand behind what you submit.
