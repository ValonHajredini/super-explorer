import Foundation

// The one way the spreadsheet preview parses XML, and its three layers against a hostile file (XXE, "billion laughs"):
//
// 1. `SheetXML.prolog(of:)` reads the prolog BEFORE the parser sees a byte, and `parse` goes on only for a plain document:
//    UTF-8 or UTF-16 (what the Office and OpenDocument packaging rules allow), no `<!DOCTYPE`, a root element next. An Office
//    or OpenDocument part never has a DOCTYPE, and without one there is no entity to declare, internal or external.
//    This is the layer that refuses: `XMLParser` does not tell its delegate about an EXTERNAL entity declaration while
//    `shouldResolveExternalEntities` is false (measured on macOS 27 — it drops the reference and the text after it without a
//    word), so the delegate alone would show a hostile workbook with a hole in it instead of refusing it. A part that DECLARES
//    another encoding is refused for the same reason: `XMLParser` honours `encoding="UTF-7"` (and EBCDIC), where a DOCTYPE is
//    spelled `+ADw-!DOCTYPE` and no reader of bytes sees it (measured too: such a part parsed, with the same hole).
// 2. `XMLParser` (libxml2 underneath) with `shouldResolveExternalEntities = false`: whatever a file names
//    (`file:///etc/passwd`, an http URL, an external DTD), the parser never goes and reads it.
// 3. A delegate that STOPS at the first entity declaration it is told about (internal ones are reported).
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
        guard prolog(of: data) == .element else { throw SheetError.damaged }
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

    /// What a part starts with, read from its bytes.
    enum Prolog: Equatable {
        /// UTF-8 or UTF-16, an optional XML declaration, comments and processing instructions, then the root element: the only
        /// kind `parse` hands to the parser.
        case element
        /// A `<!DOCTYPE` before the root element.
        case doctype
        /// The XML declaration names an encoding that is not the one the bytes are in (UTF-8 / UTF-16): the parser would read
        /// other characters than this check did.
        case foreignEncoding
        /// Anything else: empty, not XML, a prolog that never ends, bytes of an encoding this check does not read.
        case unreadable
    }

    /// Does the document have a `<!DOCTYPE` before its root element?
    static func declaresDoctype(_ data: Data) -> Bool { prolog(of: data) == .doctype }

    /// Reads only the prolog — the XML declaration, comments, processing instructions and white space that may come before the
    /// root element — so it costs nothing on a 50 MB sheet, and a `<!DOCTYPE` that is only text further down (inside a comment or
    /// a CDATA section of the body) is not mistaken for one. UTF-8 and UTF-16 (with a byte-order mark, or recognised by the zero
    /// bytes of its first `<`) are read; nothing else is `.element`.
    static func prolog(of data: Data) -> Prolog {
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> Prolog in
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
            /// The character at `index`; 0 past the end, 0xFF for a UTF-16 unit that is not ASCII.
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
            func isSpace(_ c: UInt8) -> Bool { c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D }
            func isLetter(_ c: UInt8) -> Bool { (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A) }

            var i = 0
            // the XML declaration, when there is one, is the very first thing: every `name="value"` in it is read, and an
            // `encoding` must be the one the bytes are in
            if has("<?xml", at: 0), isSpace(at(5)) {
                i = 5
                while true {
                    while isSpace(at(i)) { i += 1 }
                    if has("?>", at: i) {
                        i += 2
                        break
                    }
                    let nameStart = i
                    while isLetter(at(i)) { i += 1 }
                    let isEncoding = i - nameStart == 8 && has("encoding", at: nameStart)
                    guard i > nameStart else { return .unreadable }
                    while isSpace(at(i)) { i += 1 }
                    guard at(i) == 0x3D else { return .unreadable }  // =
                    i += 1
                    while isSpace(at(i)) { i += 1 }
                    let quote = at(i)
                    guard quote == 0x22 || quote == 0x27 else { return .unreadable }
                    i += 1
                    var value: [UInt8] = []
                    while i < count, at(i) != quote {
                        if value.count < 40 { value.append(at(i)) }
                        i += 1
                    }
                    guard i < count else { return .unreadable }
                    i += 1
                    if isEncoding {
                        let name = String(decoding: value, as: UTF8.self).lowercased()
                        let allowed = step == 1 ? ["utf-8", "utf8", "us-ascii", "ascii"] : ["utf-16", "utf-16le", "utf-16be"]
                        guard allowed.contains(name) else { return .foreignEncoding }
                    }
                }
            }
            while i < count {
                let c = at(i)
                if isSpace(c) {
                    i += 1
                } else if has("<?", at: i) {
                    guard let next = skip(past: "?>", from: i + 2) else { return .unreadable }
                    i = next
                } else if has("<!--", at: i) {
                    guard let next = skip(past: "-->", from: i + 4) else { return .unreadable }
                    i = next
                } else if has("<!DOCTYPE", at: i) {
                    return .doctype
                } else {
                    // the root element: `<` and the first character of a name (a letter, `_`, `:` or anything beyond ASCII)
                    let first = at(i + 1)
                    return c == 0x3C && (isLetter(first) || first == 0x5F || first == 0x3A || first >= 0x80) ? .element : .unreadable
                }
            }
            return .unreadable
        }
    }

    /// The value of the attribute whose name is `name`, with or without a namespace prefix (`r:id` and `id`).
    static func attribute(_ attributes: [String: String], local name: String) -> String? {
        if let value = attributes[name] { return value }
        for (key, value) in attributes where key.hasSuffix(":" + name) { return value }
        return nil
    }
}
