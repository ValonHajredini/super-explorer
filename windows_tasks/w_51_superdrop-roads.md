# w_51 · Super Drop: The fastest road

- **Mac story:** NB8
- **Rule book:** §15 · **samples:** roads, frames
- **Status:** not built (only the best road is used) (checked 2026-12-23, see the end)

Read `superdrop_brief.md` first.

## Acceptance criteria
- [ ] Cable before Wi-Fi, and the map says which.
- [ ] A better road takes over without a pause.
- [ ] One to four lines by measurement.

The full criteria are the Mac story's in `docs/plan/slices.md`; the ones above are the ones a person sees.

## Done when
The samples pass in Core tests, `W51_*` e2e proves the criteria between real copies of the app, and what was not verified is written here.

## Status (checked 2026-12-23)

A strict reading of the tests, not of reports. The engine suite (`~SuperDropEngine`) was run on the merged tree; the e2e suites were read, not re-run in this pass.

- **Cable before Wi-Fi, and the map says which**: *partly.* the best road is chosen and its word shown from what the transport tells (`SuperDropRoads.Shown`, Core `roads.json` vectors in `SuperDropMapRulesTests`); no e2e and no real cable tried. The directory transport used in tests only says `other`.
- **A better road takes over without a pause**: *not built.* one line per transfer, no road switch mid-transfer.
- **One to four lines by measurement**: *not built.* `lines` is not said in the hello (the engine's `Lines` stays 1); a `join` is answered `error unknown`. The wire pieces exist in Core (`SuperDropLines`, `roads.json`) but no session uses them.
