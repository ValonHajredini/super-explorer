# w_17 · Search this folder and below

- **Phase:** Phase 3 · Default and daily use
- **Size:** M
- **Ports Mac story:** S1
- **Depends on:** w_05
- **Status:** done (the real Windows Search index and the real-keyboard Ctrl+F are hand checks; changes made by other programs are not followed)

## Goal
Ctrl+F searches the current folder and its subfolders as you type.

## Acceptance criteria
- [x] Results replace the list while searching; Esc, an emptied field or Back return to the folder with its selection.
- [x] Scopes: this folder and below (default), this folder only, this PC.
- [x] Matching ignores case and accents; the match is highlighted; a column shows where each file lives.
- [x] A switch skips heavy folders (`node_modules`, `.git`, `bin`, `obj`…).
- [x] Results are capped at 5,000 with a note; the walk is cancelled on every keystroke.
- [x] Results follow renames and deletes; they can be opened, copied, dragged, renamed.

## Windows notes
- Port `NameFolding`, `Search` (the walk with workers). "This PC" asks the Windows Search index.
- Never follow junctions or links during the walk.

## Done when
Core tests ported; e2e searches a fixture tree; a 20,000-file benchmark stays responsive.
