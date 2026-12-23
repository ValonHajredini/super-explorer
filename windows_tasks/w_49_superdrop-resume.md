# w_49 · Super Drop: A broken connection continues

- **Mac story:** NB6
- **Rule book:** §13 · **samples:** resume, frames
- **Status:** done in the engine; no e2e, a Mac never tried (checked 2026-12-23, see the end)

Read `superdrop_brief.md` first.

## Acceptance criteria
- [ ] A lost line pauses and continues by itself, without asking again and without sending checked files twice.
- [ ] Quitting is a pause.
- [ ] After 24 hours without contact: Try again or Remove.

The full criteria are the Mac story's in `docs/plan/slices.md`; the ones above are the ones a person sees.

## Done when
The samples pass in Core tests, `W49_*` e2e proves the criteria between real copies of the app, and what was not verified is written here.

## Status (checked 2026-12-23)

A strict reading of the tests, not of reports. The engine suite (`~SuperDropEngine`) was run on the merged tree; the e2e suites were read, not re-run in this pass.

- **A lost line pauses and continues by itself, without asking again and without sending checked files twice**: *done.* engine `ACutLineInTheMiddleOfABigFileGoesOnFromTheLastSafeByte…`, `ACutLineInTheMiddleOfManyFiles…`, `TwentyFourCutsAtRandomPointsKeepTheRecordTrueAndResendOnlyWhatItLacked` (records read right after each cut), `TheReceivingProcessKilledInTheMiddleContinues…`; shown to bite (hash check off, answers out of order, truncation removed, and eleven earlier mutations).
- **Quitting is a pause**: *done.* engine `BothSidesQuitAndStartedAgainContinueByThemselves`.
- **After 24 hours without contact: Try again or Remove**: *done in the engine; the buttons are not tested.* engine `AfterTwentyFourHoursBothSayNoContactAndTryAgainAndRemoveWork`; no e2e clicks Try again or Remove. `resume:1` is said in the hello; a resume against a real Mac was never run.
