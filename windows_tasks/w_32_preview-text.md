# w_32 · Preview text, code and Markdown

- **Phase:** Phase 5 · Previews and extras
- **Size:** M
- **Ports Mac story:** P2
- **Depends on:** w_31
- **Status:** not started

## Goal
Read text files in the pane, with colours and rendered Markdown.

## Acceptance criteria
- [ ] Syntax colours for the 28 languages of the Mac app, line numbers for code.
- [ ] Markdown rendered (headings, lists, tasks, tables, code blocks) with a Rendered / Source switch.
- [ ] Links are shown and never followed without asking; images in Markdown are never loaded.
- [ ] Caps: 1 MB read, 20,000 lines shown, with a note saying which cap applied.
- [ ] Binary, empty and unreadable files show a sentence.
- [ ] Find in the previewed text.

## Windows notes
- Port `TextKinds`, `TextDecoding`, `SyntaxHighlighter`, `SyntaxScanners`, `SyntaxLanguages`, `MarkdownDocument` (the Mac parser leans on Foundation's Markdown: pick a .NET parser and keep the block model).

## Done when
Core tests ported, including the linear-time hostile inputs.
