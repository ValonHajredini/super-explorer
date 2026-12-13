import CoreGraphics
import CoreText
import Foundation

/// PDFs made for the P3 tests, with Core Graphics and by hand (a test must not depend on a PDF someone has on their disk).
enum PDFFixtures {
    // MARK: Core Graphics

    /// A real PDF with live text: page `i` draws `pages[i]` — the first line big, the others 14 pt below it.
    /// - Parameters:
    ///   - password: makes it a locked PDF (the user password; the owner password is a different one).
    ///   - linkPage: puts an `https` link over the whole page (a click anywhere is a click on a link).
    static func make(
        pages: [[String]], size: CGSize = CGSize(width: 612, height: 792), password: String? = nil, linkOnEveryPage: URL? = nil
    ) -> Data {
        let data = NSMutableData()
        let consumer = CGDataConsumer(data: data)!
        var box = CGRect(origin: .zero, size: size)
        var info: [CFString: Any] = [kCGPDFContextTitle: "Fixture"]
        if let password {
            info[kCGPDFContextUserPassword] = password
            info[kCGPDFContextOwnerPassword] = password + "-owner"
            info[kCGPDFContextEncryptionKeyLength] = 128
        }
        let context = CGContext(consumer: consumer, mediaBox: &box, info as CFDictionary)!
        for lines in pages {
            context.beginPDFPage(nil)
            context.setFillColor(CGColor(gray: 0, alpha: 1))
            for (row, line) in lines.enumerated() {
                let font = CTFontCreateWithName("Helvetica" as CFString, row == 0 ? 40 : 14, nil)
                let attributes: [CFString: Any] = [kCTFontAttributeName: font, kCTForegroundColorFromContextAttributeName: true]
                let text = CFAttributedStringCreate(nil, line as CFString, attributes as CFDictionary)!
                let ctLine = CTLineCreateWithAttributedString(text)
                let y = row == 0 ? size.height - 102 : size.height - 152 - CGFloat(row - 1) * 24
                context.textPosition = CGPoint(x: 72, y: y)
                CTLineDraw(ctLine, context)
            }
            context.fill(CGRect(x: 72, y: size.height - 132, width: size.width - 144, height: 3))
            if let linkOnEveryPage { context.setURL(linkOnEveryPage as CFURL, for: CGRect(origin: .zero, size: size)) }
            context.endPDFPage()
        }
        context.closePDF()
        return data as Data
    }

    /// Alpha / Beta / "Gamma Beta": "Beta" is on pages 2 and 3, so Find has two hits.
    static func threePages(password: String? = nil) -> Data {
        make(pages: [["Alpha"], ["Beta"], ["Gamma Beta"]], password: password)
    }

    /// `count` pages, each "Section N" and "unique-N".
    static func long(_ count: Int) -> Data {
        make(pages: (1...count).map { ["Section \($0)", "unique-\($0)"] })
    }

    /// A page that looks like a paper form (labels with lines to write on, boxes to tick) and has no form fields of its own:
    /// PDFKit finds the fields itself, on a queue of its own, once the page is on screen.
    static func paperForm(size: CGSize = CGSize(width: 612, height: 792)) -> Data {
        let data = NSMutableData()
        let consumer = CGDataConsumer(data: data)!
        var box = CGRect(origin: .zero, size: size)
        let context = CGContext(consumer: consumer, mediaBox: &box, nil)!
        context.beginPDFPage(nil)
        context.setStrokeColor(CGColor(gray: 0, alpha: 1))
        context.setLineWidth(1)
        func draw(_ line: String, x: CGFloat, y: CGFloat, size: CGFloat = 14) {
            let font = CTFontCreateWithName("Helvetica" as CFString, size, nil)
            let attributes: [CFString: Any] = [kCTFontAttributeName: font]
            let text = CFAttributedStringCreate(nil, line as CFString, attributes as CFDictionary)!
            context.textPosition = CGPoint(x: x, y: y)
            CTLineDraw(CTLineCreateWithAttributedString(text), context)
        }
        draw("Application Form", x: 72, y: 720, size: 28)
        for (row, label) in ["First name:", "Last name:", "Address:", "City:", "Phone:", "Email:", "Date:", "Signature:"].enumerated() {
            let y = 660 - CGFloat(row) * 40
            draw(label, x: 72, y: y)
            context.move(to: CGPoint(x: 180, y: y - 2))
            context.addLine(to: CGPoint(x: 540, y: y - 2))
            context.strokePath()
        }
        for (row, label) in ["I agree to the terms", "Send me the newsletter"].enumerated() {
            let y = 300 - CGFloat(row) * 32
            context.stroke(CGRect(x: 72, y: y - 2, width: 14, height: 14))
            draw(label, x: 96, y: y)
        }
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }

    // MARK: by hand

    /// A valid PDF written byte by byte (so it can carry what Core Graphics will not write: a JavaScript OpenAction, JavaScript and
    /// jump annotations, a padding object that makes the file big).
    /// Objects: 1 catalog, 2 pages, 3 font, page `i` is 4 + 2i with its content at 5 + 2i, then `extra`.
    static func raw(pages: [[String]], catalog: String = "", pageExtra: String = "", extra: [String] = [], padding: Int = 0) -> Data {
        var objects: [Data] = []
        func text(_ s: String) -> Data { Data(s.utf8) }
        let kids = pages.indices.map { "\(4 + $0 * 2) 0 R" }.joined(separator: " ")
        objects.append(text("<< /Type /Catalog /Pages 2 0 R \(catalog) >>"))
        objects.append(text("<< /Type /Pages /Kids [\(kids)] /Count \(pages.count) >>"))
        objects.append(text("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>"))
        for (i, lines) in pages.enumerated() {
            let body = lines.enumerated().map { row, line in
                let fontSize = row == 0 ? 40 : 14
                let y = row == 0 ? 690 : 640 - (row - 1) * 24
                return "BT /F1 \(fontSize) Tf 72 \(y) Td (\(line)) Tj ET"
            }.joined(separator: "\n") + "\n72 660 468 3 re f"
            objects.append(
                text(
                    "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Contents \(5 + i * 2) 0 R /Resources << /Font << /F1 3 0 R >> >> \(pageExtra) >>"
                ))
            objects.append(text("<< /Length \(body.utf8.count) >>\nstream\n\(body)\nendstream"))
        }
        for e in extra { objects.append(text(e)) }
        if padding > 0 {
            var big = text("<< /Length \(padding) >>\nstream\n")
            big.append(Data(repeating: 0x20, count: padding))
            big.append(text("\nendstream"))
            objects.append(big)
        }
        var file = text("%PDF-1.4\n")
        var offsets: [Int] = []
        for (i, body) in objects.enumerated() {
            offsets.append(file.count)
            file.append(text("\(i + 1) 0 obj\n"))
            file.append(body)
            file.append(text("\nendobj\n"))
        }
        let xref = file.count
        var tail = "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n"
        for offset in offsets { tail += String(format: "%010d 00000 n \n", offset) }
        tail += "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n"
        file.append(text(tail))
        return file
    }

    /// A two-page PDF whose pages are each ONE big link (a click anywhere lands on it). `link` is the entry of the link annotation that
    /// says what it does — an action (`/A << … >>`) or a destination (`/Dest …`) — and `openAction` what the document asks for the moment
    /// it is opened. (Core Graphics writes only plain address links, so these are written by hand.) Page 2 is object 6.
    static func linked(_ link: String, openAction: String? = nil, title: String = "Linked") -> Data {
        raw(
            pages: [[title], ["Second"]],
            catalog: openAction.map { "/OpenAction \($0)" } ?? "",
            pageExtra: "/Annots [ 8 0 R ]",
            extra: ["<< /Type /Annot /Subtype /Link /Rect [0 0 612 792] /Border [0 0 0] \(link) >>"])
    }

    /// Everything a PDF can hang on a link that is NOT a plain web address. None of it may do anything when clicked. Every target is
    /// one that does not exist (no such file, scheme, app or host), so even a preview that failed this test would start nothing here.
    static let hostileLinks: [(name: String, link: String)] = [
        ("javascript", "/A << /S /JavaScript /JS (app.launchURL\\('https://se-test.invalid/from-script', true\\)) >>"),
        ("file", "/A << /S /URI /URI (file:///private/tmp/se-p3-no-such-target) >>"),
        ("scheme", "/A << /S /URI /URI (se-p3-no-such-scheme:run) >>"),
        ("disguised", "/A << /S /URI /URI (https://example.com@se-test.invalid/) >>"),
        ("relative", "/A << /S /URI /URI (other.html) >>"),
        ("launch", "/A << /S /Launch /F (/private/tmp/se-p3-no-such-app.app) >>"),
        ("jump", "/Dest [6 0 R /Fit]"),
        ("named", "/A << /S /Named /N /NextPage >>"),
        ("remote", "/A << /S /GoToR /F (se-p3-no-such-other.pdf) /D [0 /Fit] >>"),
        // a web address, but 10,000 bytes long (`PDFPreview.maxLinkLength` is 8,192): not a link
        ("long", "/A << /S /URI /URI (https://se-test.invalid/\(String(repeating: "a", count: 10_000))) >>"),
    ]

    /// What a hostile file asks for the moment it is opened: the link's own action (a script, a file, a launch, a jump…) when the link
    /// has one, else JavaScript.
    static func openAction(of link: String) -> String {
        link.hasPrefix("/A ") ? String(link.dropFirst(3)) : scriptOnOpen
    }

    /// JavaScript the document asks to run when it opens.
    static let scriptOnOpen = "<< /S /JavaScript /JS (app.alert\\('SCRIPT RAN'\\)) >>"
}
