# w_55 · Super Drop: Why can't I see the other computer?

- **Mac story:** NB12
- **Rule book:** §19 · **samples:** versions, txt
- **Status:** done, one point on screen unverified (checked 2026-12-23, see the end)

Read `superdrop_brief.md` first.

## Acceptance criteria
- [ ] The checklist in the fixed order, with the button that fixes it, and Windows' Public network check.
- [ ] Connect by address.
- [ ] Needs an update.

The full criteria are the Mac story's in `docs/plan/slices.md`; the ones above are the ones a person sees.

## Done when
The samples pass in Core tests, `W55_*` e2e proves the criteria between real copies of the app, and what was not verified is written here.

## Status (checked 2026-12-23)

A strict reading of the tests, not of reports. The engine suite (`~SuperDropEngine`) was run on the merged tree; the e2e suites were read, not re-run in this pass.

- **The checklist in the fixed order, with the button that fixes it, and Windows' Public network check**: *done.* `W55_SuperDropWhyAndConnectTests.TheChecklistNamesTheProblemAndOffersOneFix`; Core `TheWindowsChecklistIsInItsFixedOrderWithThePublicCheckAfterTheFirewall`, `EachProblemHasItsSentenceAndAtMostOneButton`, `ARuleThatBlocksTheProgramIsDetected…`; `SuperDropProbesTests` read this PC's firewall and block rules (read only). The fix buttons open Windows settings pages: not opened in tests.
- **Connect by address**: *done.* `ConnectByAddressPutsAComputerOnTheMapThatBonjourCannotSee`; engine `ATypedAddressFindsTheComputerFromItsKeyAndHelloAndAsksNothing`, `EverySentenceOfWhatCanGoWrong`.
- **Needs an update**: *done in the engine and Core; the screen is unverified.* engine `ComputersWithNoProtocolInCommonSayWhoNeedsTheUpdateAndNothingIsAsked`, Core `versions.json` and `AppVersionRules`; the map shows the incompatibility's subtitle but no e2e sets another version, and no "Check for updates" button was found in the app code.
