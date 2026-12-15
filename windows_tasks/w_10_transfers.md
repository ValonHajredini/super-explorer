# w_10 · A big copy shows its progress and can be cancelled

- **Phase:** Phase 2 · Core explorer
- **Size:** M
- **Ports Mac story:** TR1
- **Depends on:** w_09
- **Status:** done, except that the taskbar progress is not verified by eye (Windows 10 22H2)

## Goal
Long copies and moves show progress in the app, can be cancelled, and take turns when they touch the same folders.

## Acceptance criteria
- [x] A progress ring in the toolbar appears after 0.4 s and opens a list of running transfers.
- [x] Each row: "Copying 3 items to "Downloads"", bytes done, time left, current file, Cancel.
- [x] Cancel leaves no half-written file; finished items stay.
- [x] Two transfers into the same folders run one after the other; unrelated ones run side by side.
- [x] Closing the app while transfers run cancels them cleanly first.
- [ ] Taskbar progress on the app's button.

## Windows notes
- Progress and cancel from `IFileOperationProgressSink` (or `CopyFile2` callbacks if finer control is needed).
- Port `TransferLanes`, `TransferText`, `TransferPlan`.

## Done when
An e2e with a throttled copy watches, cancels and quits mid-copy.

## Notes

- Explorer's engine still does the work. The app gives it its own `IOperationsProgressDialog`, which brings bytes, the current
  file and Cancel. With Windows' progress window gone, a name clash is asked in Windows' plainer dialogs: "Move File" (Move and
  Replace / Don't move / keep both) and "Confirm Folder Replace" (Yes / No) instead of "Replace or Skip Files". Two w_09 tests
  press those buttons now.
- A cancel inside a folder keeps the files already finished in it (as Explorer does; the Mac removes the item under way).
- Taskbar: the e2e proves that Windows accepts the calls, not that the button shows the bar. Look once by hand.
- Delete and Recycle keep Windows' own progress window.
- A move to another volume, cancelled part-way, is not tested (one volume on the test machine).
