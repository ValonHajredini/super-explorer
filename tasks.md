# Super Explorer — tasks

Status as of Sunday 13 December 2026, 03:32. P4, P5 and MS1 are done, on GitLab main and installed (build 234).
1302 unit tests pass. The full e2e run: 595 of 611 passed; the failing suites were rerun one at a time.

Open:
- Intermittent e2e tests: file-operations rename cancel, Quick Look from the preview corner icon, gallery preview
  aspect and new-file-in-strip. A folder's change watcher sometimes never reports a change.
- Old .xls files are not previewed. Column view draws no selection rectangle.

## Done: on GitLab main (38)

- [x] S0.1 — app window, file list
- [x] SB1 — sidebar
- [x] L1 — fast big folders
- [x] V1 — icon view
- [x] V2 — column view
- [x] V3 — gallery view
- [x] N1 — address bar
- [x] N2 — tabs and windows
- [x] Q1 — Quick Look (Space)
- [x] ST1 — status bar
- [x] S1 — search
- [x] S2 — search inside files
- [x] F1 — copy, move, rename, trash
- [x] G1 — folder groups
- [x] D1 — drag and drop
- [x] D2 — drag and drop everywhere
- [x] LB1 — launcher bar
- [x] I1 — Get Info / Inspector
- [x] C1 — right-click menu
- [x] TR1 — copy progress, Cancel
- [x] U1 — undo / redo ⌘Z
- [x] P1 — preview pane ⇧⌘P
- [x] R2 — DMG, About, release
- [x] T1 — colour tags
- [x] FLK — test-reliability fixes
- [x] DS1 — Drop Stack
- [x] SP1 — split view, 4 panes
- [x] CR1 — content search crash fix
- [x] DS2 — View ▸ Hide Drop Stack
- [x] P3 — PDF preview
- [x] R1 — open from Dock / Finder (Dock drop, `open -a`, Open With, privacy prompt: check by hand)
- [x] P2 — code / text / Markdown preview
- [x] P6 — video / audio preview
- [x] FIX — a PDF no longer crashes the app
- [x] FS1 — folder sizes
- [x] P5 — spreadsheet preview (old .xls files are not supported)
- [x] P4 — HTML + ZIP preview (scripts run, no network)
- [x] MS1 — mouse back/forward buttons + easier selection rectangle (try with the MX Master)

## Not done (5)

### Not started

- [ ] TM1 — terminal (no longer blocked, SP1 is in)
- [ ] TM2 — terminal follows folder
- [ ] I2 — share, compress, rename many
- [ ] K1 — command palette
- [ ] K2 — Settings
