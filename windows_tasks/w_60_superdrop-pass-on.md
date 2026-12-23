# w_60 · Super Drop: Computers that are out of reach

- **Mac story:** NB16
- **Rule book:** §23 · **samples:** passon
- **Status:** partly: far computers are drawn on sd_near; asking through another computer is not built (checked 2026-12-23, see the end)

Read `superdrop_brief.md` first.

## Acceptance criteria
- [ ] Drawn as Reached through NAME, can be asked and answer.
- [ ] The computer in between sees nothing; files still go over a network.

The full criteria are the Mac story's in `docs/plan/slices.md`; the ones above are the ones a person sees.

## Done when
The samples pass in Core tests, `W60_*` e2e proves the criteria between real copies of the app, and what was not verified is written here.

## Status before the exchange was merged (checked 2026-12-23)

A strict reading of the tests, not of reports. The engine suite (`~SuperDropEngine`) was run on the merged tree; the e2e suites were read, not re-run in this pass.

- **Drawn as Reached through NAME, can be asked and answer**: *partly.* on `windows/sd_near` (commit `291b3cf`, NOT yet merged into `windows/superdrop`): who-is-near passing, "Reached through NAME" for trusted computers, strangers counted, distances into the layout, the "Help pass signals on" switch; e2e `ACarlOutOfReachIsSeenThroughBobAndTheExchangeIsSwitchedOff`, `WithoutHelpNothingIsPassedOnAndAFarComputerNobodyTrustsIsOnlyCounted` there. On `windows/superdrop` `SuperDropPassOnCenter` is an empty stub. **Asking and answering through another computer is not built**: `ExchangeAvailable = false`; sealed envelopes that arrive are counted and dropped (it waits for the offer message to carry a ticket). Core rules and `passon.json` vectors are tested (`SuperDropRadioPassOnTests`).
- **The computer in between sees nothing; files still go over a network**: *partly.* relay behaviour is Core-tested; a file goes over the network as an ordinary send. No test of a question through a relay.

## State of the exchange (merged into main 2026-12-23; ExchangeAvailable = true)
Built: sealed question, answer and one-time ticket (`SuperDropPassOnCenter.Exchange.cs`, engine send gate and ticket spender). First full W60 run: 7 of 8 passed; the ticket test then passed alone once.
Left to do:
- Run the whole W60 class again on a quiet machine.
- Read why `W57 AHandPlacedComputerNeverMovesByItself` failed in the last run (4 m 38 s, not read).
- Run `~SuperDropEngine` and the Core tests after the engine hooks.
- Mutate "ticket one use", "ticket bound to sender", "relay shows nothing", restore, and look at the w_60 pictures.
- The joiner's Wi-Fi notification when the app is not in front; node texts must not overlap another node's disc.
