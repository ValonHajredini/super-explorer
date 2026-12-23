# w_50 · Super Drop: Trust a computer, or block it

- **Mac story:** NB7
- **Rule book:** §14 · **samples:** pairing
- **Status:** done, the check mark not asserted (checked 2026-12-23, see the end)

Read `superdrop_brief.md` first.

## Acceptance criteria
- [ ] The same six digits on both screens; trusted only when both pressed They match.
- [ ] A trusted computer has a green check; the same name with another key is called out.
- [ ] Block refuses silently; strangers are limited.

The full criteria are the Mac story's in `docs/plan/slices.md`; the ones above are the ones a person sees.

## Done when
The samples pass in Core tests, `W50_*` e2e proves the criteria between real copies of the app, and what was not verified is written here.

## Status (checked 2026-12-23)

A strict reading of the tests, not of reports. The engine suite (`~SuperDropEngine`) was run on the merged tree; the e2e suites were read, not re-run in this pass.

- **The same six digits on both screens; trusted only when both pressed They match**: *done.* `W50_SuperDropTrustTests.BothPeoplePressTheyMatchAndTheComputerIsTrustedOnBothSides`, `TheyDontMatchTrustsNobody`; engine `APairingRidesWithTheFileBothSeeTheSameCode…`, `TwoMinutesWithoutAnAnswerTrustNothing`; `pairing.json` vectors. Never run against a Mac.
- **A trusted computer has a green check; the same name with another key is called out**: *partly.* trust stored: e2e reads `trusted`; the lookalike rule: engine `ALookalikeIsFlaggedAndBlockDuringAQuestionEndsItAtOnce` and Core. The green check and the "Not the … you trust" wording are not asserted on screen.
- **Block refuses silently; strangers are limited**: *done.* `ABlockedComputerIsRefusedWithoutACard`, engine `ABlockedOrHiddenComputerIsRefusedBeforeAnyCardAndLimitsTellHowLong`.
