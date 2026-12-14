# w_38 · Column view

- **Phase:** Phase 5 · Previews and extras
- **Size:** L
- **Ports Mac story:** V2
- **Depends on:** w_05, w_31
- **Status:** not started

## Goal
Miller columns: each folder opens a column to its right, with a preview column for a file.

## Acceptance criteria
- [ ] Arrow keys walk columns; the pane's folder is the deepest column with a selection.
- [ ] A change on disk reloads only its column.
- [ ] Column widths drag and are remembered.
- [ ] A file shows a preview column: picture, name, type, dates.
- [ ] Rename, right-click, drag and drop, type-to-select work per column.
- [ ] A folder that vanishes under the columns is handled by w_20.

## Windows notes
- No Windows control exists: built from virtualised lists in a horizontal scroller. Port `ColumnLayout` (`ColumnPlan`) unchanged.

## Done when
Core tests ported; e2e walks, renames and drops in columns.
