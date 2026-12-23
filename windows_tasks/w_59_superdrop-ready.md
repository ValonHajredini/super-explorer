# w_59 · Super Drop: The map is ready before I open it

- **Mac story:** NB15
- **Rule book:** §22 · **samples:** signal
- **Status:** done on stand-ins; the real helper radio unverified (checked 2026-12-23, see the end)

Read `superdrop_brief.md` first.

## Acceptance criteria
- [ ] The helper listens in short bursts, only with both switches on.
- [ ] What it saw is on the map at once.

The full criteria are the Mac story's in `docs/plan/slices.md`; the ones above are the ones a person sees.

## Done when
The samples pass in Core tests, `W59_*` e2e proves the criteria between real copies of the app, and what was not verified is written here.

## Status (checked 2026-12-23)

A strict reading of the tests, not of reports. The engine suite (`~SuperDropEngine`) was run on the merged tree; the e2e suites were read, not re-run in this pass.

- **The helper listens in short bursts, only with both switches on**: *done on stand-ins.* `W59_SuperDropReadyTests.TheSignalWindowExistsOnlyWhileBothSwitchesAreOnAndGoesWithinASecondWhenEitherGoesOff`, `TurningTheBluetoothSwitchOffDeletesTheWindowAndTheCacheAndTheHelpersRadioStops`; Core `W59_HelperNeverNamesTheSignalKeysTests` (a source scan). The real duty cycle on a laptop was not measured.
- **What it saw is on the map at once**: *done on stand-ins.* `TheHelperListensInBurstsResolvesATrustedComputerKeepsACacheAndTheAppDrawsItAtOnce`.
