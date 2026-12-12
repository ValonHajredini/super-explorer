import Foundation
import Testing

@testable import SuperExplorerCore

@Suite("PDF preview — files, labels, current page, thumbnails, zoom")
struct PreviewPDFTests {
    @Test func aPDFIsRecognisedByItsTypeOrItsExtension() {
        #expect(PDFPreview.isPDF(contentType: "com.adobe.pdf", ext: "pdf"))
        #expect(PDFPreview.isPDF(contentType: "com.adobe.pdf", ext: ""), "the system's type is enough")
        #expect(PDFPreview.isPDF(contentType: nil, ext: "PDF"), "no type, the extension decides — in any case")
        #expect(PDFPreview.isPDF(contentType: "public.data", ext: "pdf"))
        #expect(!PDFPreview.isPDF(contentType: "public.plain-text", ext: "txt"))
        #expect(!PDFPreview.isPDF(contentType: nil, ext: ""))
    }

    @Test func theLabelsNameThePageAndClampIt() {
        #expect(PDFPreview.pageLabel(page: 2, count: 12) == "Page 2 of 12")
        #expect(PDFPreview.pageLabel(page: 0, count: 12) == "Page 1 of 12")
        #expect(PDFPreview.pageLabel(page: 99, count: 12) == "Page 12 of 12")
        #expect(PDFPreview.clampPage(5, count: 0) == 1, "an empty document has a page 1")
        #expect(PDFPreview.clampPage(-3, count: 4) == 1)
    }

    // MARK: links

    @Test func onlyAWebAddressIsALinkAClickMayOpen() {
        func link(_ s: String) -> String? { PDFPreview.webLink(URL(string: s))?.absoluteString }
        #expect(link("https://example.com/a?b=c#d") == "https://example.com/a?b=c#d")
        #expect(link("http://example.com") == "http://example.com")
        #expect(link("HTTPS://Example.com/") == "HTTPS://Example.com/", "the scheme is compared without case")
        #expect(link("https://example.com:8443/x") != nil)
        #expect(PDFPreview.webLink(nil) == nil)
        for refused in [
            "file:///etc/passwd", "file:///Applications/Calculator.app", "javascript:alert(1)", "mailto:someone@example.com", "tel:+123",
            "x-apple.systempreferences:com.apple.preference.security", "ftp://example.com/file", "smb://server/share", "data:text/html,hi",
            "vnc://example.com", "ssh://example.com", "shortcuts://run-shortcut?name=x", "/etc/passwd", "relative/page.html", "//example.com/x",
            "https:///nohost", "https://", "http:example.com",
        ] {
            #expect(link(refused) == nil, "\(refused) must not open")
        }
    }

    @Test func aWebAddressThatHidesWhereItGoesIsRefused() {
        #expect(PDFPreview.webLink(URL(string: "https://apple.com@evil.example/")) == nil, "a name before the host: it goes to evil.example")
        #expect(PDFPreview.webLink(URL(string: "https://apple.com:pw@evil.example/")) == nil)
        let long = "https://example.com/" + String(repeating: "a", count: PDFPreview.maxLinkLength)
        #expect(PDFPreview.webLink(URL(string: long)) == nil, "a megabyte of address is not a link")
    }

    @Test func anAddressAParserCouldReadTwoWaysIsRefused() {
        func link(_ s: String) -> String? { PDFPreview.webLink(URL(string: s))?.absoluteString }
        // a browser reads "\\" as "/" (the host would be evil.example); Foundation reads a name before the host — either way, refused
        #expect(link("https://evil.example\\@apple.com/") == nil)
        #expect(link("https://apple.com\\@evil.example/") == nil)
        #expect(link("https://apple.com%40evil.example@evil.example/") == nil)
        #expect(link("https://@evil.example/") == nil, "an empty name is still a name")
        #expect(link("https://:@evil.example/") == nil)
        #expect(link("https:evil.example") == nil && link("https:/evil.example") == nil, "no host")
        // an address that only LOOKS odd but goes where it says is a web address like any other
        #expect(link("https://example.com/@user") != nil && link("https://example.com/?next=a@b") != nil && link("https://example.com/#a@b") != nil)
        #expect(link("http://[::1]:8080/") != nil && link("http://127.0.0.1/") != nil)
        let longest = "https://example.com/" + String(repeating: "a", count: PDFPreview.maxLinkLength - 20)
        #expect(link(longest) == longest && link(longest + "a") == nil, "the limit is \(PDFPreview.maxLinkLength) bytes")
    }

    // MARK: PDFKit's context menu

    @Test func theContextMenuKeepsOnlyItsHarmlessLines() {
        typealias Line = PDFPreview.MenuLine
        // what PDFKit offers on text that reads like a web address (macOS 27)
        let onAnAddress: [Line] = [
            .action("openRepresentedLink:"), .action(nil) /* Open With ▸ */, .separator, .action("_openPreview"), .action("runActionForDictionary:"), .separator,
            .action("_rvMenuItemAction"), .action("_searchInGoogle:"), .separator, .action("copy:"), .action("copyLink:"), .separator,
            .action("_setAutoSize:"), .action("zoomIn:"), .action("zoomOut:"), .action("_setActualSize:"), .separator,
            .action("_setSinglePage:"), .action("_setSinglePageScrolling:"), .action("_setDoublePage:"), .action("_setDoublePageScrolling:"), .separator,
            .action("goToNextPage:"), .action("goToPreviousPage:"),
        ]
        let kept = PDFPreview.keptMenuLines(onAnAddress).map { onAnAddress[$0] }
        #expect(
            kept == [
                .action("_rvMenuItemAction"), .action("_searchInGoogle:"), .separator, .action("copy:"), .action("copyLink:"), .separator,
                .action("_setAutoSize:"), .action("zoomIn:"), .action("zoomOut:"), .action("_setActualSize:"), .separator,
                .action("goToNextPage:"), .action("goToPreviousPage:"),
            ])
        for opens in ["openRepresentedLink:", "_openPreview", "runActionForDictionary:", "submenuAction:", "print:", "aLineALaterMacOSAdds:"] {
            #expect(!PDFPreview.allowedMenuActions.contains(opens), "\(opens) must not be in the menu")
            #expect(PDFPreview.keptMenuLines([.action(opens)]).isEmpty)
        }
        // dividers: none first, none last, never two in a row; nothing left = no menu
        #expect(PDFPreview.keptMenuLines([.separator, .action("copy:"), .separator, .separator, .action("zoomIn:"), .separator]) == [1, 3, 4])
        #expect(PDFPreview.keptMenuLines([.action("openRepresentedLink:"), .separator, .action("copy:")]) == [2])
        #expect(PDFPreview.keptMenuLines([.action("copy:"), .separator, .action("_openPreview")]) == [0])
        #expect(PDFPreview.keptMenuLines([.action(nil), .separator, .action("_openPreview")]).isEmpty && PDFPreview.keptMenuLines([]).isEmpty)
    }

    @Test func aClickIsAPressAndAReleaseInOnePlace() {
        #expect(PDFPreview.isClick(downX: 10, downY: 10, upX: 10, upY: 10))
        #expect(PDFPreview.isClick(downX: 10, downY: 10, upX: 13, upY: 7))
        #expect(!PDFPreview.isClick(downX: 10, downY: 10, upX: 30, upY: 10), "a drag across a link opens nothing")
        #expect(!PDFPreview.isClick(downX: 10, downY: 10, upX: 10, upY: 15))
    }

    // MARK: the current page (Hap's currentPageAt)

    private func extents(_ pairs: [(Int, Double, Double)]) -> [PDFPreview.PageExtent] {
        pairs.map { .init(page: $0.0, top: $0.1, bottom: $0.2) }
    }

    @Test func theCurrentPageStaysWhileItIsFullyInView() {
        // a 400-tall view: page 1 whole (0…300), page 2 starts at 310
        let e = extents([(1, 0, 300), (2, 310, 610)])
        #expect(PDFPreview.currentPage(current: 1, extents: e, viewTop: 0, viewBottom: 400, count: 3) == 1)
        #expect(PDFPreview.currentPage(current: 2, extents: e, viewTop: 0, viewBottom: 400, count: 3) == 1, "page 2 is only partly in view")
    }

    @Test func otherwiseThePageThatFillsMostOfTheViewWins() {
        // scrolled 200 down: page 1 shows 100, page 2 shows 300
        let e = extents([(1, -200, 100), (2, 110, 410)])
        #expect(PDFPreview.currentPage(current: 1, extents: e, viewTop: 0, viewBottom: 400, count: 3) == 2)
        // two equals: the first one
        let tie = extents([(1, -100, 200), (2, 200, 500)])
        #expect(PDFPreview.currentPage(current: 3, extents: tie, viewTop: 0, viewBottom: 400, count: 3) == 1)
    }

    @Test func atTheEndTheLastPageWinsOverTheSliverAbove() {
        let e = extents([(2, -290, 10), (3, 20, 320)])
        #expect(PDFPreview.currentPage(current: 2, extents: e, viewTop: 0, viewBottom: 400, count: 3) == 3)
    }

    @Test func noVisiblePageKeepsTheCurrentOneInRange() {
        #expect(PDFPreview.currentPage(current: 2, extents: [], viewTop: 0, viewBottom: 400, count: 3) == 2)
        #expect(PDFPreview.currentPage(current: 9, extents: [], viewTop: 0, viewBottom: 400, count: 3) == 3)
    }

    // MARK: the strip of thumbnails

    @Test func theStripFollowsTheWidthUntilTheUserChooses() {
        #expect(PDFPreview.showsThumbnails(width: 268, choice: nil), "the default pane (300 pt) gives the renderer 268")
        #expect(!PDFPreview.showsThumbnails(width: 208, choice: nil), "the narrowest pane (240 pt) gives it 208")
        #expect(PDFPreview.showsThumbnails(width: 208, choice: true), "a choice to show wins over the width")
        #expect(!PDFPreview.showsThumbnails(width: 600, choice: false), "and so does a choice to hide")
        #expect(PDFPreview.showsThumbnails(width: 0, choice: nil), "before the first layout the strip is assumed")
        #expect(!PDFPreview.showsThumbnails(width: 0, choice: nil, previous: false))
    }

    @Test func theStripDoesNotFlickerWhenAPaneIsDraggedAcrossTheLine() {
        let line = PDFPreview.thumbnailsMinimumWidth
        let h = PDFPreview.thumbnailsHysteresis
        #expect(PDFPreview.showsThumbnails(width: line - h + 1, choice: nil, previous: true), "on: it stays a little below the line")
        #expect(!PDFPreview.showsThumbnails(width: line - h - 1, choice: nil, previous: true))
        #expect(!PDFPreview.showsThumbnails(width: line + h - 1, choice: nil, previous: false), "off: it waits a little above the line")
        #expect(PDFPreview.showsThumbnails(width: line + h, choice: nil, previous: false))
    }

    @Test func theChoiceIsSavedAsJSONAndAnEmptyFileMeansNoChoice() throws {
        let data = try JSONEncoder().encode(PDFPreview.Settings(thumbnails: true))
        #expect(try JSONDecoder().decode(PDFPreview.Settings.self, from: data).thumbnails == true)
        #expect(try JSONDecoder().decode(PDFPreview.Settings.self, from: Data("{}".utf8)).thumbnails == nil)
        #expect(PDFPreview.Settings.namespace == "preview-pdf")
    }

    // MARK: zoom

    @Test func zoomStepsAreTheImagePreviewsSteps() {
        #expect(PDFPreview.zoomStep(scale: 0.329, direction: 1) == 0.5, "from Fit at 32.9 % up to the next multiple of 25 %")
        #expect(PDFPreview.zoomStep(scale: 0.5, direction: 1) == 0.75)
        #expect(PDFPreview.zoomStep(scale: 1, direction: -1) == 0.75)
        #expect(PDFPreview.zoomStep(scale: 8, direction: 1) == 8, "no further than 800 %")
    }

    @Test func zoomLimitsAndLabels() {
        #expect(PDFPreview.canZoomIn(scale: 1) && !PDFPreview.canZoomIn(scale: 8))
        #expect(PDFPreview.canZoomOut(scale: 1) && !PDFPreview.canZoomOut(scale: 0.05))
        #expect(PDFPreview.isActualSize(scale: 1) && PDFPreview.isActualSize(scale: 1.004) && !PDFPreview.isActualSize(scale: 1.1))
        #expect(PDFPreview.zoomLabel(scale: 0.329, isFit: true) == "Fit")
        #expect(PDFPreview.zoomLabel(scale: 1.25, isFit: false) == "125%")
    }
}

@Suite("PDF preview — the find state")
struct PDFFindStateTests {
    private func searching(_ query: String = "beta", found: Int = 0) -> PDFFindState {
        var state = PDFFindState()
        state.start(query)
        for _ in 0..<found { _ = state.found() }
        return state
    }

    @Test func aFreshStateIsIdleAndSaysNothing() {
        let state = PDFFindState()
        #expect(!state.isActive && !state.isSearching && state.label == "" && state.current == nil)
        var spaces = PDFFindState()
        spaces.start("   ")
        #expect(!spaces.isActive && !spaces.isSearching && spaces.label == "", "a query of spaces looks for nothing")
    }

    @Test func theCounterGrowsWhileTheSearchRunsAndSettlesWhenItEnds() {
        var state = searching()
        #expect(state.label == "Searching…")
        _ = state.found()
        #expect(state.label == "1 of 1+" && state.current == 0)
        _ = state.found()
        _ = state.found()
        #expect(state.label == "1 of 3+")
        state.finish()
        #expect(state.label == "1 of 3" && !state.isSearching)
        var none = searching()
        none.finish()
        #expect(none.label == "No matches")
    }

    @Test func nextAndPreviousWrapAround() {
        var state = searching(found: 3)
        state.finish()
        let forward = [state.next(), state.next(), state.next()]
        #expect(forward == [1, 2, 0], "past the last comes the first")
        let backward = [state.previous(), state.previous()]
        #expect(backward == [2, 1])
        state.select(0)
        #expect(state.label == "1 of 3")
        state.select(7)
        #expect(state.current == 0, "an index out of range is ignored")
        var empty = searching()
        empty.finish()
        let none = [empty.next(), empty.previous()]
        #expect(none == [nil, nil])
    }

    @Test func theCapStopsTheSearchAndSaysSo() {
        var state = searching()
        var kept = 0
        for _ in 0..<PDFFindState.maxMatches where state.found() { kept += 1 }
        #expect(kept == 2000)
        let beyond = state.found()
        #expect(!beyond, "the 2,001st match is not kept")
        #expect(state.isCapped && !state.isSearching && state.count == 2000)
        #expect(state.label == "1 of 2000+")
        let after = state.found()
        #expect(!after, "nothing is taken after the end")
    }

    @Test func aNewQueryDropsEverythingOfTheOldOne() {
        var state = searching(found: 4)
        state.finish()
        _ = state.next()
        state.start("gamma")
        #expect(state.count == 0 && state.current == nil && state.isSearching && state.query == "gamma")
        state.clear()
        #expect(!state.isActive && state.label == "")
    }
}
