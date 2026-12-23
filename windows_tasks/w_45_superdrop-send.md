# w_45 · Super Drop: Send a file; the other person accepts or declines

- **Mac story:** NB2
- **Rule book:** §8 to §10 · **samples:** certificate, frames
- **Status:** done, with a gap (checked 2026-12-23, see the end)

Read `superdrop_brief.md` first.

## Acceptance criteria
- [ ] Send files… on a computer; the other side gets a card with name, picture, file and size, Accept and Decline.
- [ ] No byte of a file leaves before Accept.
- [ ] The line is TLS 1.3 with both keys checked; the wrong computer gets nothing.
- [ ] The file arrives in Downloads, checked, marked as downloaded, never over another file.
- [ ] Declined, no answer, cancelled and not enough space each say so on the sender's side.

The full criteria are the Mac story's in `docs/plan/slices.md`; the ones above are the ones a person sees.

## Done when
The samples pass in Core tests, `W45_*` e2e proves the criteria between real copies of the app, and what was not verified is written here.

## Status (checked 2026-12-23)

A strict reading of the tests, not of reports. The engine suite (`~SuperDropEngine`) was run on the merged tree; the e2e suites were read, not re-run in this pass.

- **Send files… on a computer; the other side gets a card with name, picture, file and size, Accept and Decline**: *done.* `W45_SuperDropSendTests.AFileIsSentAcceptedAndArrivesWithItsBytesAndItsMark`, engine `OneFileGoesFromOneEngineToAnotherOverRealTls`. The question card's picture is not asserted.
- **No byte of a file leaves before Accept**: *done.* engine `BytesBeforeTheAcceptCloseTheLineAndWriteNothing`; the sender machine is Core-tested.
- **The line is TLS 1.3 with both keys checked; the wrong computer gets nothing**: *done between Windows apps.* `SuperDropTlsTests` (TLS 1.2 refused both ways, wrong ALPN refused, client without a certificate refused, wrong computer fails before a byte), engine `TheWrongComputerGetsNothingAndTheSenderSaysSo`. Interop was measured against OpenSSL 3.5 only (brief); a real Mac is a hand check.
- **The file arrives in Downloads, checked, marked as downloaded, never over another file**: *done.* `ZoneId=3` asserted in the e2e; hash and sizes: engine `AWrongHashRemovesEverythingAndSaysChecksum`, `AWrongSizeOrAWrongIdOrAnOutOfOrderFileCloseTheLine`; `ANameThatIsTakenGetsTheNextNumber`; `CtrlZTakesWhatArrivedBackOutOfDownloads`. The e2e uses a stand-in Downloads folder, never the user's.
- **Declined, no answer, cancelled and not enough space each say so on the sender's side**: *done in the engine; two not asserted on screen.* declined and cancelled: e2e (`DecliningWritesNothingAndTheSenderIsToldDeclined`, `TheSenderCanCancelWhileTheQuestionWaits`); no answer and not enough space: engine tests only (`AQuestionNobodyAnswersEndsAsNoAnswerOnBothSides`, `NotEnoughSpaceAndAFileTooBigForTheDiskAreRefusedBeforeAnyByte`); the sentences are Core-tested.
