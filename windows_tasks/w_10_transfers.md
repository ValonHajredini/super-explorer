# w_10 · A big copy shows its progress and can be cancelled

- **Phase:** Phase 2 · Core explorer
- **Size:** M
- **Ports Mac story:** TR1
- **Depends on:** w_09
- **Status:** not started

## Goal
Long copies and moves show progress in the app, can be cancelled, and take turns when they touch the same folders.

## Acceptance criteria
- [ ] A progress ring in the toolbar appears after 0.4 s and opens a list of running transfers.
- [ ] Each row: "Copying 3 items to "Downloads"", bytes done, time left, current file, Cancel.
- [ ] Cancel leaves no half-written file; finished items stay.
- [ ] Two transfers into the same folders run one after the other; unrelated ones run side by side.
- [ ] Closing the app while transfers run cancels them cleanly first.
- [ ] Taskbar progress on the app's button.

## Windows notes
- Progress and cancel from `IFileOperationProgressSink` (or `CopyFile2` callbacks if finer control is needed).
- Port `TransferLanes`, `TransferText`, `TransferPlan`.

## Done when
An e2e with a throttled copy watches, cancels and quits mid-copy.
