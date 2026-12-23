# w_48 · Super Drop: Names and Mac data arrive safely

- **Mac story:** NB5, NB5b
- **Rule book:** §11, §12 · **samples:** names, macdata
- **Status:** done in the engine and Core; no e2e of its own (checked 2026-12-23, see the end)

Read `superdrop_brief.md` first.

## Acceptance criteria
- [ ] Names Windows cannot hold are changed by the rules and both sides can see which.
- [ ] A file the disk cannot hold is declined before any byte.
- [ ] Dates, hidden and read-only are applied; the rest of a Mac file's data survives Mac to Windows to Mac.

The full criteria are the Mac story's in `docs/plan/slices.md`; the ones above are the ones a person sees.

## Done when
The samples pass in Core tests, `W48_*` e2e proves the criteria between real copies of the app, and what was not verified is written here.

## Status (checked 2026-12-23)

A strict reading of the tests, not of reports. The engine suite (`~SuperDropEngine`) was run on the merged tree; the e2e suites were read, not re-run in this pass.

- **Names Windows cannot hold are changed by the rules and both sides can see which**: *done.* engine `NamesWindowsCannotHoldAreChangedAndBothSidesSayHowMany`, `NamesAreWrittenByWindowsRulesAndBothSidesAreToldWhichChanged`; e2e `W47_…ANameWindowsCannotHoldIsChangedAndBothSidesSayWhat`; `names.json` vectors.
- **A file the disk cannot hold is declined before any byte**: *done.* engine `NotEnoughSpaceAndAFileTooBigForTheDiskAreRefusedBeforeAnyByte` (stand-in volume facts); `SuperDropWalkerTests.TheVolumeIsAskedAndNeverGuessed`. A real FAT32 volume was not tried.
- **Dates, hidden and read-only are applied; the rest of a Mac file's data survives Mac to Windows to Mac**: *done between two Windows engines; never with a Mac.* engine `DatesFlagsAndMacDataAreKeptTheWayWindowsKeepsThem` (applied, then forwarded back byte for byte), `ALinkArrivesAsAnEmptyFileWithTheTargetInTheStream`, `macdata.json` vectors. A real Mac sending or receiving was never run.
