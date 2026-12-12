import Foundation

// The one way the spreadsheet preview parses XML, and its three layers against a hostile file (XXE, "billion laughs"):
//
// 1. `SheetXML.declaresDoctype` reads the prolog BEFORE the parser sees a byte and refuses a part that has a `<!DOCTYPE`.
//    An Office or OpenDocument part never has one, and without a DOCTYPE there is no entity to declare, internal or external.
//    This is the layer that refuses: `XMLParser` does not tell its delegate about an EXTERNAL entity declaration while
//    `shouldResolveExternalEntities` is false (measured on macOS 27 — it drops the reference and the text after it without a
//    word), so the delegate alone would show a hostile workbook with a hole in it instead of refusing it.
// 2. `XMLParser` (libxml2 underneath) with `shouldResolveExternalEntities = false`: whatever a file names
//    (`file:///etc/passwd`, an http URL, an external DTD), the parser never goes and reads it.
// 3. A delegate that STOPS at the first entity declaration it is told about (internal ones are reported), for a prolog the
//    first layer could not read (an encoding it does not know).
//
// The delegates below never write outside their own state and check `cancel` every few thousand elements.

/// A SAX delegate base: counts elements for cancellation, refuses entity declarations, remembers why it stopped.
class SheetXMLHandler: NSObject, XMLParserDelegate {
    private let cancel: SheetCancel
    private var elements = 0
    /// Set when the delegate itself stopped the parse (cancelled, hostile, a limit reached): not an XML error.
    private(set) var stoppedBy: SheetError?
    private(set) var hostile = false
    var stoppedOnPurpose = false

    init(cancel: SheetCancel) { self.cancel = cancel }

    /// Count an element; stops the parse when cancelled. Subclasses call this from `didStartElement`.
    final func tick(_ parser: XMLParser) {
        elements += 1
        if elements & 0xFFF == 0, cancel() {
            stoppedBy = .cancelled
            parser.abortParsing()
        }
    }

    /// Stop on purpose (a limit was reached): the rows read so far are good.
    final func stop(_ parser: XMLParser) {
        stoppedOnPurpose = true
        parser.abortParsing()
    }

    func parser(_ parser: XMLParser, foundInternalEntityDeclarationWithName name: String, value: String?) { refuse(parser) }

    func parser(_ parser: XMLParser, foundExternalEntityDeclarationWithName name: String, publicID: String?, systemID: String?) {
        refuse(parser)
    }

    func parser(_ parser: XMLParser, foundUnparsedEntityDeclarationWithName name: String, publicID: String?, systemID: String?, notationName: String?) {
        refuse(parser)
    }

    private func refuse(_ parser: XMLParser) {
        hostile = true
        stoppedBy = .damaged
        parser.abortParsing()
    }
}

enum SheetXML {
    /// Run `handler` over `data`. Throws `SheetError.cancelled` / `.damaged`.
    /// - Parameter partial: `data` may be cut anywhere (the part hit its size limit): a parse error at the end is expected, and not
    ///   an error — what the handler collected before it is good. A part that is NOT cut and does not parse is `damaged`.
    @discardableResult
    static func parse(_ data: Data, with handler: SheetXMLHandler, partial: Bool = false) throws -> Bool {
        if declaresDoctype(data) { throw SheetError.damaged }
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.shouldProcessNamespaces = true
        parser.shouldReportNamespacePrefixes = false
        parser.delegate = handler
        let finished = parser.parse()
        if let stop = handler.stoppedBy { throw stop }
        if handler.stoppedOnPurpose { return false }
        if !finished, !partial { throw SheetError.damaged }
        return finished
    }

    /// Does the document have a `<!DOCTYPE` before its root element? Reads only the prolog — the XML declaration, comments,
    /// processing instructions and white space that may come before it — so it costs nothing on a 50 MB sheet, and a `<!DOCTYPE`
    /// that is only text further down (inside a comment or a CDATA section of the body) is not mistaken for one. UTF-8 and
    /// UTF-16 (with a byte-order mark, or recognised by the zero bytes of its first `<`) are read; in anything else the answer
    /// is `false` and the parser's own two layers stand.
    static func declaresDoctype(_ data: Data) -> Bool {
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> Bool in
            let bytes = raw.bindMemory(to: UInt8.self)
            var start = 0
            var step = 1
            var low = 0  // where the ASCII byte of a UTF-16 unit sits
            if bytes.count >= 3, bytes[0] == 0xEF, bytes[1] == 0xBB, bytes[2] == 0xBF {
                start = 3
            } else if bytes.count >= 2, bytes[0] == 0xFF, bytes[1] == 0xFE {
                (start, step, low) = (2, 2, 0)
            } else if bytes.count >= 2, bytes[0] == 0xFE, bytes[1] == 0xFF {
                (start, step, low) = (2, 2, 1)
            } else if bytes.count >= 2, bytes[0] == 0x3C, bytes[1] == 0 {
                (step, low) = (2, 0)
            } else if bytes.count >= 2, bytes[0] == 0, bytes[1] == 0x3C {
                (step, low) = (2, 1)
            }
            let count = (bytes.count - start) / step
            /// The character at `index`; 0 past the end, 0xFF for anything that is not ASCII.
            func at(_ index: Int) -> UInt8 {
                guard index >= 0, index < count else { return 0 }
                let position = start + index * step
                if step == 2, bytes[position + 1 - low] != 0 { return 0xFF }
                return bytes[position + low]
            }
            func has(_ text: StaticString, at index: Int) -> Bool {
                text.withUTF8Buffer { wanted in
                    for (offset, byte) in wanted.enumerated() where at(index + offset) != byte { return false }
                    return true
                }
            }
            /// The index just after the next `text` at or after `index`, or `nil`.
            func skip(past text: StaticString, from index: Int) -> Int? {
                var i = index
                while i < count {
                    if has(text, at: i) { return i + text.utf8CodeUnitCount }
                    i += 1
                }
                return nil
            }
            var i = 0
            while i < count {
                let c = at(i)
                if c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D {
                    i += 1
                } else if has("<?", at: i) {
                    guard let next = skip(past: "?>", from: i + 2) else { return false }
                    i = next
                } else if has("<!--", at: i) {
                    guard let next = skip(past: "-->", from: i + 4) else { return false }
                    i = next
                } else {
                    return has("<!DOCTYPE", at: i)  // else the root element, or not XML at all: the parser says
                }
            }
            return false
        }
    }

    /// The value of the attribute whose name is `name`, with or without a namespace prefix (`r:id` and `id`).
    static func attribute(_ attributes: [String: String], local name: String) -> String? {
        if let value = attributes[name] { return value }
        for (key, value) in attributes where key.hasSuffix(":" + name) { return value }
        return nil
    }
}
