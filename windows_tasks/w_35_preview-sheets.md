# w_35 · Preview spreadsheets without Office

- **Phase:** Phase 5 · Previews and extras
- **Size:** M
- **Ports Mac story:** P5
- **Depends on:** w_31
- **Status:** done (branch windows/w_35)

## Goal
A read-only grid for CSV, TSV, XLSX and ODS.

## Acceptance criteria
- [x] Column letters, row numbers, sheet tabs, a bold header row, numbers right-aligned.
- [x] Formula cells show the cached value; a Values / Formulas switch.
- [x] CSV delimiter and encoding are detected.
- [x] Limits on cells and bytes with a "Showing the first N rows" note.
- [x] Hostile files (XML entity tricks, ZIP bombs) are refused with a sentence.

## Windows notes
- Port the `Sheet*` readers unchanged in behaviour; .NET's `XmlReader` with DTD processing prohibited.

## Done when
Core tests ported, hostile fixtures included.
