# w_33 · Preview PDFs

- **Phase:** Phase 5 · Previews and extras
- **Size:** M
- **Ports Mac story:** P3
- **Depends on:** w_31
- **Status:** done on branch `windows/w_33` (Windows.Data.Pdf renders, own Core reader for links and Find; decision in windows/README.md)

## Goal
Read a PDF in the pane.

## Acceptance criteria
- [ ] Pages scroll; "Page 2 of 12", next / previous page, zoom, fit.
- [ ] Find in the PDF with a match count.
- [ ] A locked PDF asks for its password; the password is never stored.
- [ ] Only checked web links open, and only on a click; nothing else in a PDF runs or opens.
- [ ] A damaged PDF shows a sentence; a 2,000-page PDF opens quickly.

## Windows notes
- Decide: the Edge web view's PDF viewer (find built in, harder to lock down) or `Windows.Data.Pdf` (render only, own find). Record the choice.
- Port `PreviewPDF` link rules.

## Done when
E2e with hostile link fixtures proves nothing opens.
