# w_60 · Super Drop: Computers that are out of reach

- **Mac story:** NB16
- **Rule book:** §23 · **samples:** passon
- **Status:** in progress

Read `superdrop_brief.md` first.

## Acceptance criteria
- [ ] Drawn as Reached through NAME, can be asked and answer.
- [ ] The computer in between sees nothing; files still go over a network.

The full criteria are the Mac story's in `docs/plan/slices.md`; the ones above are the ones a person sees.

## Done when
The samples pass in Core tests, `W60_*` e2e proves the criteria between real copies of the app, and what was not verified is written here.

## State of the exchange on windows/sd_near (not merged; ExchangeAvailable = true there)
Built: sealed question, answer and one-time ticket (`SuperDropPassOnCenter.Exchange.cs`, engine send gate and ticket spender). First full W60 run: 7 of 8 passed; the ticket test then passed alone once.
Left to do:
- Run the whole W60 class again on a quiet machine.
- Read why `W57 AHandPlacedComputerNeverMovesByItself` failed in the last run (4 m 38 s, not read).
- Run `~SuperDropEngine` and the Core tests after the engine hooks.
- Mutate "ticket one use", "ticket bound to sender", "relay shows nothing", restore, and look at the w_60 pictures.
- The joiner's Wi-Fi notification when the app is not in front; node texts must not overlap another node's disc.
