# w_47 · Super Drop: Send many files and whole folders

- **Mac story:** NB4
- **Rule book:** §9.3, §9.10, §10 · **samples:** paths, frames
- **Status:** done with gaps (checked 2026-12-23, see the end)

Read `superdrop_brief.md` first.

## Acceptance criteria
- [ ] Any mix of files and folders is one question and one transfer, with progress, speed, time left and Cancel on both sides.
- [ ] A hostile list is refused before anything is written.
- [ ] A cancelled transfer leaves nothing.

The full criteria are the Mac story's in `docs/plan/slices.md`; the ones above are the ones a person sees.

## Done when
The samples pass in Core tests, `W47_*` e2e proves the criteria between real copies of the app, and what was not verified is written here.

## Status (checked 2026-12-23)

A strict reading of the tests, not of reports. The engine suite (`~SuperDropEngine`) was run on the merged tree; the e2e suites were read, not re-run in this pass.

- **Any mix of files and folders is one question and one transfer, with progress, speed, time left and Cancel on both sides**: *partly.* one question and one transfer: `W47_SuperDropFolderTests.AFolderArrivesAsOneTransferWithItsWholeTree`, engine `FoldersAndManyFilesArriveAsOneTransferWithTheirNames`. Cancel on both sides: engine `CancelByTheSenderOrTheReceiverLeavesNothingBehind`. Speed and time left in the transfers row: Core text rules only; no test reads them on screen.
- **A hostile list is refused before anything is written**: *done.* engine `ADotDotInTheListClosesTheLineBeforeAnythingIsMade`, `OnlyOneOfferPerLineAndAListThatDisagreesWithTheOfferCloseTheLine`, `DuplicateMembersAndUnknownTypes…`; Core `paths.json` vectors.
- **A cancelled transfer leaves nothing**: *done.* engine `CancelByTheSenderOrTheReceiverLeavesNothingBehind`, `ACancelWhileWorkersAreStillFinishingFilesRemovesEverything`, `SuperDropTreeWriterTests.ACancelLeavesNothingAtAll`.
