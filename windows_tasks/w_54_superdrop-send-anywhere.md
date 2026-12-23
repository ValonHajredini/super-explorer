# w_54 · Super Drop: Send from anywhere, and the history

- **Mac story:** NB11
- **Rule book:** §18 · **samples:** none
- **Status:** partly (checked 2026-12-23, see the end)

Read `superdrop_brief.md` first.

## Acceptance criteria
- [ ] Right-click, File menu, drop on a computer in the sidebar or on the map, the Drop Stack, the palette.
- [ ] Always a copy.
- [ ] The last 100 transfers with Show in Explorer.

The full criteria are the Mac story's in `docs/plan/slices.md`; the ones above are the ones a person sees.

## Done when
The samples pass in Core tests, `W54_*` e2e proves the criteria between real copies of the app, and what was not verified is written here.

## Status (checked 2026-12-23)

A strict reading of the tests, not of reports. The engine suite (`~SuperDropEngine`) was run on the merged tree; the e2e suites were read, not re-run in this pass.

- **Right-click, File menu, drop on a computer in the sidebar or on the map, the Drop Stack, the palette**: *partly.* right-click menu and choose mode: `W54_SuperDropSendAnywhereTests.TheRightClickMenuListsComputersAndSendsACopy`, `ChooseModeSendsToTheComputerThatIsClicked`. Not built: computer rows in the sidebar (it has one row, "Super Drop"). Built but not asserted: a drop on a map node (`DragOver` in `SuperDropSendAnywhere`), the Drop Stack's Send menu (`dropstack.send`), the `superdrop.send-to.N` commands in the File menu and palette.
- **Always a copy**: *done for the menu send.* the e2e checks the sender's file is still there after the send; a drop's cursor is not tested.
- **The last 100 transfers with Show in Explorer**: *done.* `TheHistoryKeepsWhatHappenedAndClearAsksFirst` (Show and Clear included); Core `TheHistoryKeepsTheLastHundred…`, `ShowInExplorerShowsTheFolderOfTheFirstItemThatIsStillThere`.
