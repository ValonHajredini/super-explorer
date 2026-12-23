# w_57 · Super Drop: Arrange by distance

- **Mac story:** NB13
- **Rule book:** §20 · **samples:** signal
- **Status:** done on stand-ins; the real radio unverified (checked 2026-12-23, see the end)

Read `superdrop_brief.md` first.

## Acceptance criteria
- [ ] Off until turned on: no Bluetooth object before.
- [ ] Near computers are drawn near, without trembling; hand-placed ones never move.

The full criteria are the Mac story's in `docs/plan/slices.md`; the ones above are the ones a person sees.

## Done when
The samples pass in Core tests, `W57_*` e2e proves the criteria between real copies of the app, and what was not verified is written here.

## Status (checked 2026-12-23)

A strict reading of the tests, not of reports. The engine suite (`~SuperDropEngine`) was run on the merged tree; the e2e suites were read, not re-run in this pass.

- **Off until turned on: no Bluetooth object before**: *done.* `W57_SuperDropBluetoothTests.NothingIsMadeBeforeTheSwitchAndTheOfferTurnsItOnAndOffAgain` (counters stay 0).
- **Near computers are drawn near, without trembling; hand-placed ones never move**: *done on the stand-in air.* `NearComputersAreDrawnNearWithoutTremblingAndTheKeysAreHandedOver`, `AHandPlacedComputerNeverMovesByItself`, Core `W57_NearLayoutRulesTests`, `signal.json` vectors. The real Windows radio (`SuperDropWinBluetoothRadio`) was measured on this PC to listen only (its adapter never starts advertising; Settings says so); no two real computers ever heard each other.
