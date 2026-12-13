# Super Explorer — tasks

Status as of Sunday 13 December 2026, 01:05. P6 is on GitLab main. Build and unit tests pass (1066). Two e2e tests that wait on a file
change still fail when run alone (folder card count, Quick Look redraw); they are being compared with the build
from before today's merges. The full e2e run is still owed.

## Done: on GitLab main (33)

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

## Not done (9)

### In review

- [ ] FS1 — folder sizes

### Unfinished (WIP commit)

- [ ] P4 — HTML + ZIP preview
- [ ] P5 — spreadsheet preview
- [ ] MS1 — mouse back/forward buttons + easier selection rectangle

### Not started

- [ ] TM1 — terminal (no longer blocked, SP1 is in)
- [ ] TM2 — terminal follows folder
- [ ] I2 — share, compress, rename many
- [ ] K1 — command palette
- [ ] K2 — Settings
