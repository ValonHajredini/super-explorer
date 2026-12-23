# w_56 · Super Drop: Receive while Super Explorer is closed

- **Mac story:** NB3b
- **Rule book:** §16.8, §22.6 · **samples:** none
- **Status:** done on stand-ins; the real sign-in start unverified (checked 2026-12-23, see the end)

Read `superdrop_brief.md` first.

## Acceptance criteria
- [ ] Off until turned on; a tray icon with the waiting questions.
- [ ] The app and the helper never announce at once and are one computer with one ID.

The full criteria are the Mac story's in `docs/plan/slices.md`; the ones above are the ones a person sees.

## Done when
The samples pass in Core tests, `W56_*` e2e proves the criteria between real copies of the app, and what was not verified is written here.

## Status (checked 2026-12-23)

A strict reading of the tests, not of reports. The engine suite (`~SuperDropEngine`) was run on the merged tree; the e2e suites were read, not re-run in this pass.

- **Off until turned on; a tray icon with the waiting questions**: *done on stand-ins.* `W56_SuperDropTrayHelperTests` (off by default: no process, no value, no lock; takes over when the app is closed; a question in the menu; turn off from the tray or the app; a crash of either; a second helper leaves; a moved app; the uninstaller). The real tray icon and a real start at sign-in were not seen (the e2e uses a file in place of the Run key): hand check.
- **The app and the helper never announce at once and are one computer with one ID**: *done.* `AppClosedTheHelperTakesOverReceivesAfterAcceptInItsMenuAndTheAppComingBackHandsTheNetworkBackWithTheSameId`; Core `SuperDropHandOverTests`.
