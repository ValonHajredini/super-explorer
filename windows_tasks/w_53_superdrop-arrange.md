# w_53 · Super Drop: Arrange the map

- **Mac story:** NB10
- **Rule book:** §17 · **samples:** placements, identicon, txt
- **Status:** done (checked 2026-12-23, see the end)

Read `superdrop_brief.md` first.

## Acceptance criteria
- [ ] Drag or use the keyboard; it stays that way.
- [ ] A trusted computer that is away stays, grey, with last seen.
- [ ] Your own name and colour; a list form.

The full criteria are the Mac story's in `docs/plan/slices.md`; the ones above are the ones a person sees.

## Done when
The samples pass in Core tests, `W53_*` e2e proves the criteria between real copies of the app, and what was not verified is written here.

## Status (checked 2026-12-23)

A strict reading of the tests, not of reports. The engine suite (`~SuperDropEngine`) was run on the merged tree; the e2e suites were read, not re-run in this pass.

- **Drag or use the keyboard; it stays that way**: *done.* `W53_SuperDropArrangeTests.AComputerMovesByPointerAndByKeyStaysWhereItWasPutAndResetAsksFirst` (pointer, Ctrl+Shift+arrows, kept after a relaunch, Reset asks first).
- **A trusted computer that is away stays, grey, with last seen**: *done.* `ATrustedComputerThatLeavesStaysGreyWithLastSeenAndCannotBeSentTo`.
- **Your own name and colour; a list form**: *done.* `NameAndColourAreSeenByTheOtherComputerAndTheListSortsTheSameComputers`.
