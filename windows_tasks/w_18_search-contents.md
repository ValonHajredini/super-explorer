# w_18 · Search inside files and filter the results

- **Phase:** Phase 3 · Default and daily use
- **Size:** M
- **Ports Mac story:** S2
- **Depends on:** w_17
- **Status:** done (hand checks: the real Windows Search index with contents, a very narrow window, Narrator on the filter strip)

## Goal
Find text inside files and narrow results by kind, date and size.

## Acceptance criteria
- [x] A switch "Name | Name and contents"; content hits show a one-line snippet with the match marked.
- [x] Filters: kind, date modified (today, 7 days, 30 days, this year, custom), size larger / smaller than.
- [x] Binary files are never opened; files over 8 MB are skipped and counted in a note.
- [x] UTF-8, UTF-16 with BOM and legacy code pages are read.
- [x] Filters and the switch restart the search at once and survive ending a search.

## Windows notes
- Port `SearchContents`, `SearchFilter`, `SearchFilterLabels` as they are.

## Done when
Core tests ported; the 20,000-file e2e keeps the UI thread under its budget.
