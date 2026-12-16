# w_38 · Column view

- **Phase:** Phase 5 · Previews and extras
- **Size:** L
- **Ports Mac story:** V2
- **Depends on:** w_05, w_31
- **Status:** done

## Goal
Miller columns: each folder opens a column to its right, with a preview column for a file.

## Acceptance criteria
- [x] Arrow keys walk columns; the pane's folder is the deepest column with a selection.
- [x] A change on disk reloads only its column.
- [x] Column widths drag and are remembered.
- [x] A file shows a preview column: picture, name, type, dates.
- [x] Rename, right-click, drag and drop, type-to-select work per column.
- [x] A folder that vanishes under the columns is handled by w_20.

## Windows notes
- No Windows control exists: built from virtualised lists in a horizontal scroller. Port `ColumnLayout` (`ColumnPlan`) unchanged.

## Done when
Core tests ported; e2e walks, renames and drops in columns.
