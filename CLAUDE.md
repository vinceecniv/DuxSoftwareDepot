# Dux Software Depot

## Release notes (CHANGELOG.md)

Users read the notes in the app's update banner and on the GitHub
release, so keep them short and quick to read. Say what changed for the
user, not how it was built.

- One bullet per change: a **bold title**, then at most one short
  sentence. Leave the sentence out when the title says it all.
- No implementation detail: no component names, timings, settings paths,
  or how the old behaviour came about. If someone needs that, it belongs
  in the commit message.
- Name the issue at the end, `(#65)`. Credit a reporter only for a real
  contribution, e.g. `(#58, thanks @name)`.
- A release can open with one plain line of at most about 15 words. It is
  shown without a bullet.
- New entries go under `## Unreleased`. At release that heading becomes
  `## X.Y.Z — YYYY-MM-DD`.

`python3 scripts/release_check.py --tag vX.Y.Z` fails when a bullet in the
release's section runs over 30 words, or its opening line over 20.

Good:

```
- **Updates in the island.** On DMS 2.2+, a running update and its
  outcome show in the island.
- **The bar's count follows the run.** It now counts system packages one
  by one instead of at the end.
- **Popout font fixed.** (#65)
```

Too long: a bullet that describes the wavy progress line, the Details
button, the restart confirmation and the settings toggle in one go.

## Release steps

1. Commit "Release X.Y.Z": bump `plugin.json`, turn `## Unreleased` into
   the version heading.
2. `python3 scripts/release_check.py --tag vX.Y.Z` must pass.
3. Fast-forward `main` from the working branch, add an annotated tag,
   push the branch, `main` and the tag.
4. `gh release create vX.Y.Z --title "X.Y.Z"` with that version's
   changelog section as the notes.
5. Close the issues the release fixes, with a link to the release.

Release only when asked.
