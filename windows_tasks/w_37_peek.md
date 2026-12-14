# w_37 · Peek at a file with Space

- **Phase:** Phase 5 · Previews and extras
- **Size:** M
- **Ports Mac story:** Q1
- **Depends on:** w_31
- **Status:** not started

## Goal
Windows has no Quick Look, so the app brings its own: Space opens a large preview window.

## Acceptance criteria
- [ ] Space opens the selected file large; Space or Esc closes it.
- [ ] Arrow keys move the selection and the window follows.
- [ ] Uses the preview pane's renderers; file types they do not cover fall back to Windows' own preview handlers, then to the info card.
- [ ] Space while a name is being typed is part of the name.
- [ ] Space is ignored while a text field is edited.

## Windows notes
- Shell preview handlers (`IPreviewHandler`) cover Office and other installed types.

## Done when
E2e opens, steps and closes the peek window.
