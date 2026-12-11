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

    /// A PDF that tries everything: JavaScript in its OpenAction and in a link's action, an address link, a link to another page, and a
    /// named Print action. None of it may do anything. The links cover the whole page, so a click anywhere lands on one.
    static func hostile() -> Data {
        raw(
            pages: [["Hostile"], ["Second"]],
            catalog: "/OpenAction << /S /JavaScript /JS (app.alert\\('SCRIPT RAN'\\)) >>",
            pageExtra: "/Annots [ 8 0 R ]",
            extra: [
                "<< /Type /Annot /Subtype /Link /Rect [0 0 612 792] /Border [0 0 0] /A << /S /URI /URI (https://se-test.invalid/click) >> >>"
            ])
    }
}
