# Governance

## Who decides

nixlab has one maintainer, [@thatbagu](https://github.com/thatbagu), who decides what's built, reviews and merges changes, and makes releases. Most of the code is written with AI assistance under the maintainer's direction (see [AI_DISCLOSURE.md](AI_DISCLOSURE.md)).

Proposals and larger changes start as an [issue](https://github.com/nixlab-sh/nixlab/issues) or a [discussion](https://github.com/nixlab-sh/nixlab/discussions), so the approach can be agreed before the work is done.

## How changes land

- Every change goes through a pull request, and `main` only accepts changes whose CI has passed (the `ci-ok` check).
- Releases follow the versioning policy in [Updates: nixlab's own versions](https://nixlab.sh/docs/updates.html#nixlabs-own-versions), with notes in [CHANGELOG.md](CHANGELOG.md), and are published by the release workflow (see [CONTRIBUTING.md](CONTRIBUTING.md#releasing)).
- Security issues follow [SECURITY.md](SECURITY.md); conduct follows [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md).

## Continuity

There's no second maintainer yet, which is a risk for anyone depending on nixlab. Because nixlab is a pinned flake input, a lab keeps working on its pinned release whatever happens to the project, and the MIT license lets anyone fork it.

nixlab wants more maintainers. The natural first contribution is a [catalog entry](https://nixlab.sh/docs/catalog-entries.html): one app, self-contained, with the scaffold and checks doing most of the work - start from an open [`good first issue` catalog request](https://github.com/nixlab-sh/nixlab/issues?q=is%3Aissue+is%3Aopen+label%3A%22good+first+issue%22+label%3Acatalog) if you'd rather not pick the app yourself. Regular contributors who'd like to help maintain nixlab are welcome to say so in a discussion: becoming a co-maintainer starts with review rights, then merge and release rights.
