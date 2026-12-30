---
title: "Roadmap details - REL"
weight: 900
build:
  list: never
---

Every REL row, by ID and in allocation order. REL rows are release-time work for one release: they
stay at the end of that release's queue and are done at its release close-out, not mid-cycle.

## REL-1

**The v0.8.10 changelog covers the atmosphere rows after DOCS-61** - release-time: rewrite
`docs/content/docs/changelog/v0.8.10.md` at the release close-out from the complete
`v0.8.9..v0.8.10` commit range, and update its `CHANGELOG.md` link and date then.

The page committed in `45c0219` and closed with `DOCS-61` in `4bf3d97` was written while 106 v0.8.10
rows were still open (`GUI-233` onward). It covers only rows closed through `45c0219` and carries a
pre-release date; treat it as a draft. Cover every v0.8.10 row closed after `45c0219` with a
user-facing claim and its row ID, re-verify measured figures and captures on the bumped build, and
do not claim unshipped rows. Acceptance: `python3 scripts/docs-check`, `./scripts/build-docs
--check`, `./scripts/roadmap audit`, and `./scripts/roadmap release-check v0.8.10` after
`PROJECT-23` lands and the release closes; close only at release time.
