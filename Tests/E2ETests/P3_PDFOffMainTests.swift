import E2EKit
import Foundation
import Testing

/// PDFKit works on a PDF on queues of its own and reads the view from them. The app must survive that: it crashed
/// ("Super Explorer quit unexpectedly") while PDFKit looked for form fields on a page.
@Suite("P3 · PDFKit's background work", .serialized)
struct P3_PDFOffMainTests {
    @Test("the view's document can be read off the main thread, as PDFKit does")
    func documentReadOffMain() async throws {
        let fx = try Fixture.make(P3_PreviewPDFTests.tree())
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await P3_PreviewPDFTests.select(app, fx, "report.pdf")
            #expect(try await app.command("preview.pdf.test.read-document-off-main"))
            try await Task.sleep(for: .seconds(1))
            #expect(P3_PreviewPDFTests.pdf(try await app.state()).pageCount == 3, "the app is still there")
        }
    }

    @Test("a PDF that looks like a paper form stays open while PDFKit looks for its fields")
    func paperForm() async throws {
        var tree = P3_PreviewPDFTests.tree()
        tree["form.pdf"] = .data(PDFFixtures.paperForm())
        let fx = try Fixture.make(tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await P3_PreviewPDFTests.select(app, fx, "form.pdf")
            try await Task.sleep(for: .seconds(8))
            #expect(P3_PreviewPDFTests.pdf(try await app.state()).pageCount == 1, "the app is still there")
        }
    }
}
