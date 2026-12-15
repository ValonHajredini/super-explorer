# w_22 · Split the window into up to four panes

- **Phase:** Phase 4 · Power features
- **Size:** M
- **Ports Mac story:** SP1
- **Depends on:** w_07
- **Status:** done on Windows 10 (hand checks: Narrator Tab walk, high contrast / dark look, second monitor, Windows 11)

## Goal
One, two or four panes per tab, each a full browser.

## Acceptance criteria
- [x] Layouts: single, split right, split down, four panes; toolbar switch and shortcuts.
- [x] The active pane is marked; a click or Tab activates a pane; the chrome follows the active pane.
- [x] Dividers drag, double-click resets to half; sizes are saved in the session.
- [x] Each pane has a small header: number, back, folder, count, close.
- [x] Copy in one pane, paste in the other; drag between panes.
- [x] Panes keep a minimum size; the window's minimum grows with the layout.

## Windows notes
- Port `SplitLayout` unchanged.

## Done when
Core tests ported; e2e covers layouts, activation and a drop between panes.
