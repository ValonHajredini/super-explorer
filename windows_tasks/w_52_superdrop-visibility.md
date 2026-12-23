# w_52 · Super Drop: Who can see this PC, and where files go

- **Mac story:** NB9
- **Rule book:** §16 · **samples:** visibility
- **Status:** done, one point unasserted (checked 2026-12-23, see the end)

Read `superdrop_brief.md` first.

## Acceptance criteria
- [ ] Everyone here / Only computers I trust / Nobody, per network, following Windows' Public and Private.
- [ ] A folder of your choice for received files.
- [ ] Accept without asking, per trusted computer.

The full criteria are the Mac story's in `docs/plan/slices.md`; the ones above are the ones a person sees.

## Done when
The samples pass in Core tests, `W52_*` e2e proves the criteria between real copies of the app, and what was not verified is written here.

## Status (checked 2026-12-23)

A strict reading of the tests, not of reports. The engine suite (`~SuperDropEngine`) was run on the merged tree; the e2e suites were read, not re-run in this pass.

- **Everyone here / Only computers I trust / Nobody, per network, following Windows' Public and Private**: *done.* `W52_SuperDropVisibilityTests.OnlyTrustedAndNobodyHideThisPcFromOthersAndEveryoneShowsItAgain`, `APublicNetworkHidesThisPcUntilThePersonChoosesAndTheChoiceIsKept`, `ANetworkNobodyHasSeenAsksOnceWithThreeChoices`; Core visibility vectors. The real Network List Manager is read by `SuperDropProbesTests` on this PC only; a change of network on real hardware is a hand check.
- **A folder of your choice for received files**: *done.* `ReceivedFilesGoToTheChosenFolderAndFallBackToDownloadsWhenItIsGone`.
- **Accept without asking, per trusted computer**: *unverified.* the rule is Core-tested (`SuperDropTrustTests`, `SuperDropVisibilityTests`) and the switch exists in Settings and the node menu; no e2e flips it and sends a file to see no card.
