# w_44 · Super Drop: See the other computers on a map

- **Mac story:** NB1
- **Rule book:** §1 to §7 · **samples:** ids, identicon, txt, slots, clone
- **Status:** done with tests, parts unverified (checked 2026-12-23, see the end)

Read `superdrop_brief.md` first.

## Acceptance criteria
- [ ] Super Drop in the sidebar and the Go menu opens a tab with this PC in the middle and the others around it, each with its picture, name, system and short ID.
- [ ] A computer that appears or leaves shows within seconds; places do not jump.
- [ ] An empty map says so in plain words.
- [ ] Nothing runs, listens or announces until Super Drop was opened once.

The full criteria are the Mac story's in `docs/plan/slices.md`; the ones above are the ones a person sees.

## Done when
The samples pass in Core tests, `W44_*` e2e proves the criteria between real copies of the app, and what was not verified is written here.

## Status (checked 2026-12-23)

A strict reading of the tests, not of reports. The engine suite (`~SuperDropEngine`) was run on the merged tree; the e2e suites were read, not re-run in this pass.

- **Super Drop in the sidebar and the Go menu opens a tab with this PC in the middle and the others around it (picture, name, system, short ID)**: *done.* `W44_SuperDropMapTests.OpeningItShowsMeInTheMiddleAndAnEmptyMapSaysSo`, `ComputersFindEachOtherAndALeavingOneGoes` (os, subtitle with the short ID, nodes do not overlap). The sidebar row and Go ▸ Super Drop (Ctrl+Shift+R) are registered in `SuperDropFeature`; the e2e opens it by command, so a click on the row itself is not asserted. The picture is Core-tested (`SuperDropIdAndMapTests`, identicon samples), not asserted in the e2e.
- **A computer that appears or leaves shows within seconds; places do not jump**: *done.* `ComputersFindEachOtherAndALeavingOneGoes` (directory transport, the Mac's file format read by `SuperDropDirectoryTransportTests`); slots and the clone rule are sample tests (`slots.json`, `clone.json`). Real DNS-SD: `W44_RealMdnsCheckTests` (opt-in `SE_REAL_MDNS=1`) and `SuperDropDnsSdTests.TheRealSystemCarriesTheBytesAndSaysGoodbye` found two processes on this PC; two different computers on a real LAN were never tried (hand check).
- **An empty map says so in plain words**: *done.* `OpeningItShowsMeInTheMiddleAndAnEmptyMapSaysSo` ("Looking for computers").
- **Nothing runs, listens or announces until Super Drop was opened once**: *done.* `NobodyWhoNeverOpenedItHasAKeyAListenerOrAnAnnouncement` (no identity file, no listener, no announcement); `AComputerThatOpenedItBeforeComesBackWithoutBeingOpened`; `SuperDropCompositionTests`.
