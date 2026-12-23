# w_58 · Super Drop: Share my Wi-Fi

- **Mac story:** NB14
- **Rule book:** §21 · **samples:** share
- **Status:** done on stand-ins; real Wi-Fi never touched (checked 2026-12-23, see the end)

Read `superdrop_brief.md` first.

## Acceptance criteria
- [ ] Only to a trusted computer next to me on another network.
- [ ] The password leaves only after both people pressed, and is written nowhere.

The full criteria are the Mac story's in `docs/plan/slices.md`; the ones above are the ones a person sees.

## Done when
The samples pass in Core tests, `W58_*` e2e proves the criteria between real copies of the app, and what was not verified is written here.

## Status (checked 2026-12-23)

A strict reading of the tests, not of reports. The engine suite (`~SuperDropEngine`) was run on the merged tree; the e2e suites were read, not re-run in this pass.

- **Only to a trusted computer next to me on another network**: *done.* `W58_SuperDropShareWifiTests.TheSheetChecksTheShapeAnEnterpriseNetworkIsRefusedAndRememberIsOffByDefault`, `AnEnterpriseNetworkCannotBeSharedAndTheJoinerExplainsLocationBeforeAsking`.
- **The password leaves only after both people pressed, and is written nowhere**: *done on stand-ins.* `ThePasswordTravelsOnlyAfterBothPressedAndIsNeverWrittenAnywhere` (greps the log, state and user data), `NotNowDeclineAndAWrongCodeSendNothing`, `share.json` vectors. A real join (WlanAPI), the real Location question and a real Credential Manager entry were never made.
