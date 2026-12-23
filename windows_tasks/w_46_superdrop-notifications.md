# w_46 · Super Drop: Answer from a Windows notification

- **Mac story:** NB3
- **Rule book:** §9.5 · **samples:** none
- **Status:** done, with gaps (checked 2026-12-23, see the end)

Read `superdrop_brief.md` first.

## Acceptance criteria
- [ ] With no window in front a question is a notification with Accept and Decline.
- [ ] One answer counts, wherever it was given; the others disappear.
- [ ] An arrival has Show.

The full criteria are the Mac story's in `docs/plan/slices.md`; the ones above are the ones a person sees.

## Done when
The samples pass in Core tests, `W46_*` e2e proves the criteria between real copies of the app, and what was not verified is written here.

## Status (checked 2026-12-23)

A strict reading of the tests, not of reports. The engine suite (`~SuperDropEngine`) was run on the merged tree; the e2e suites were read, not re-run in this pass.

- **With no window in front a question is a notification with Accept and Decline**: *unverified on Windows.* `AcceptOnTheToastSavesTheFileAndTheToastGoes` asserts the stand-in notifier's actions are Accept and Decline. The real toast (`SuperDropToastNotifier`) was never shown here: a person must check it appears with the app minimised and that both buttons work.
- **One answer counts, wherever it was given; the others disappear**: *done.* Core `TheFirstThingThatLeavesOpenWins`; engine (a second answer does nothing, shown to bite); e2e checks the answer's route (`notification`), that the toast is removed and that the card goes (`DeclineOnTheToastWritesNothingAndWithdrawsTheCard`).
- **An arrival has Show**: *not verified.* the code posts it, but no test asserts a Show action or its effect.
