import Foundation

/// Pages a browser draws as nothing, made drawable for the preview (the file on disk is never touched). Two shapes, both written by
/// video tools such as HyperFrames:
///
/// - a **fragment**: everything is inside one `<template>`, which a browser never draws. The template's tags are taken away.
/// - a **composition index**: empty slots (`data-composition-src="scene.html"`) that the tool's runtime fills. The slots that start
///   at 0 s are filled with their scene's template, which gives the first frame.
///
/// A video composition (`data-composition-id`) is shown as a still: its animation scripts are taken out, so the layout its style sheet
/// describes is what is drawn, and its canvas (`data-width` / `data-height`) is scaled to fit the box. The scale is a CSS transform:
/// `pageZoom` would stop text shrinking at WebKit's minimum size and the canvas would overflow.
public enum HTMLStage {
    public struct Info: Equatable, Sendable {
        /// The canvas in CSS pixels, when the page names one.
        public var width: Int?
        public var height: Int?
        /// The page is a 3D harness that was sent the sources its stage page holds.
        public var isScene = false
        public init(width: Int? = nil, height: Int? = nil, isScene: Bool = false) {
            self.width = width
            self.height = height
            self.isScene = isScene
        }
    }

    public struct Result: Equatable, Sendable {
        public var html: Data
        public var info: Info
    }

    /// At most this many slots are filled.
    public static let slotLimit = 8
    private static let canvasRange = 100...8000

    /// `nil` when the page is neither shape: it is drawn as it is. `slot` reads a scene by the relative path a slot names.
    public static func stage(_ data: Data, slot: (String) -> Data?) -> Result? {
        guard String(data: data, encoding: .utf8) != nil else { return nil }
        let bytes = [UInt8](data)
        if let scene = scene(bytes, slot: slot) { return scene }
        let masked = mask(bytes)
        // a captions layer shows one line at a time by script: in a still every line would lie on the others
        let slots = slotTags(bytes, masked).filter { $0.start == 0 && !($0.source as NSString).lastPathComponent.lowercased().contains("caption") }
        var out: [UInt8]
        var isIndex = false

        if let template = template(masked), isFragment(masked, without: template),
            contains(bytes, "data-composition-id") || !hasScript(masked, outside: template)
        {
            out = Array(bytes[..<template.open.lowerBound])
            out += bytes[template.open.upperBound..<template.close.lowerBound]
            out += bytes[template.close.upperBound...]
        } else {
            var insertions: [(at: Int, bytes: [UInt8])] = []
            for tag in slots.prefix(slotLimit) {
                guard let source = slot(tag.source), String(data: source, encoding: .utf8) != nil else { continue }
                let scene = [UInt8](source)
                let sceneMasked = mask(scene)
                guard let template = Self.template(sceneMasked) else { continue }
                let inner = Array(scene[template.open.upperBound..<template.close.lowerBound])
                insertions.append((tag.end, scoped(inner, as: "se-scene-\(insertions.count + 1)")))
            }
            guard !insertions.isEmpty else { return nil }
            isIndex = true
            out = []
            var done = 0
            for insertion in insertions {
                out += bytes[done..<insertion.at]
                out += insertion.bytes
                done = insertion.at
            }
            out += bytes[done...]
        }

        // read before the scripts go: the tags of the filled page, its scenes included
        let isComposition = contains(out, "data-composition-id")
        let info = isComposition ? canvas(out, mask(out)) : Info()
        // a captions layer may build its lines with its own script: that one stays
        let isCaptions =
            !isIndex && tags(out, mask(out), with: "data-composition-id").contains {
                value("data-composition-id", in: $0.text)?.lowercased().contains("caption") == true
            }
        if isComposition && !isCaptions { out = withoutScripts(out) }
        if isIndex { out += Array("\n<style>[data-composition-src]{position:absolute;inset:0}</style>\n".utf8) }
        if let width = info.width, let height = info.height { out += Array(fit(width: width, height: height).utf8) }
        if isComposition { out += Array(reveal.utf8) }
        if !String(decoding: out.prefix(256), as: UTF8.self).lowercased().contains("<!doctype") {
            out = Array("<!DOCTYPE html>\n".utf8) + out
        }
        return Result(html: Data(out), info: info)
    }

    /// Put the canvas in the middle of the box, scaled so all of it is seen, and again whenever the box changes.
    private static func fit(width: Int, height: Int) -> String {
        """

        <style>html{margin:0;padding:0;overflow:hidden;background:#000}\
        body{margin:0;padding:0;position:absolute;left:0;top:0;width:\(width)px;height:\(height)px;overflow:hidden;transform-origin:0 0}</style>
        <script>(function(){function f(){var s=Math.min(innerWidth/\(width),innerHeight/\(height));\
        document.body.style.transform='translate('+(innerWidth-\(width)*s)/2+'px,'+(innerHeight-\(height)*s)/2+'px) scale('+s+')'}\
        addEventListener('resize',f);f()})()</script>

        """
    }

    /// Every scene calls its container `root`, as the index does: one name each, or the style of one (the index's opaque background
    /// first of all) lies over the others. The video tool's runtime scopes them the same way.
    private static func scoped(_ scene: [UInt8], as name: String) -> [UInt8] {
        let text = String(decoding: scene, as: UTF8.self)
            .replacingOccurrences(of: "(?<![-\\w])id\\s*=\\s*([\"'])root\\1", with: "id=$1\(name)$1", options: .regularExpression)
            .replacingOccurrences(of: "#root(?![-\\w])", with: "#\(name)", options: .regularExpression)
        return Array(text.utf8)
    }

    /// A still in which every text is hidden until the animation shows it (captions) would be empty: the first one is shown.
    private static let reveal = """

        <script>(function(){function off(e){for(;e&&e!==document.body;e=e.parentElement){var s=getComputedStyle(e);\
        if(s.opacity==='0'||s.visibility==='hidden')return true}return false}\
        var t=[].filter.call(document.body.querySelectorAll('*'),function(e){return !/^(SCRIPT|STYLE)$/.test(e.tagName)&&\
        [].some.call(e.childNodes,function(n){return n.nodeType===3&&n.textContent.trim()})});\
        if(!t.length||!t.every(off))return;for(var e=t[0];e&&e!==document.body;e=e.parentElement){var s=getComputedStyle(e);\
        if(s.opacity==='0')e.style.opacity='1';if(s.visibility==='hidden')e.style.visibility='visible'}})()</script>

        """

    /// The `preview.html` of a 3js-timelapse project is an empty room: it builds the scene from the source files its stage page
    /// (`index.html`, next to it) sends by message. The same message is sent here, with the finished text of every file. The harness
    /// draws one frame per message, and one frame is not a picture yet (lights and materials settle over the next ones): three
    /// seconds of frames are sent, each when the one before is answered.
    private static func scene(_ bytes: [UInt8], slot: (String) -> Data?) -> Result? {
        guard contains(bytes, "tl.step(d)"), contains(bytes, "__previewready"), let stage = slot("index.html"),
            let files = sources(of: stage)
        else { return nil }
        let message = """

            <script>(function(){var n=0,files=\(files);\
            function send(){window.postMessage({tl:true,i:n,t:n/30,files:files},"*")}\
            addEventListener("message",function(e){if(e.data&&e.data.tlAck!==undefined&&++n<\(sceneFrames))requestAnimationFrame(send)});send()})()</script>

            """
        return Result(html: Data(bytes + Array(message.utf8)), info: Info(isScene: true))
    }

    static let sceneFrames = 90

    private struct Source: Codable { var name: String; var text: String }

    /// `const FILES = [{"name": …, "text": …}, …]` of a stage page, as JSON that is safe inside a `<script>`.
    private static func sources(of stage: Data) -> String? {
        guard let marker = stage.range(of: Data("const FILES = [".utf8)) else { return nil }
        let bytes = [UInt8](stage)
        let start = marker.upperBound - 1
        var depth = 0
        var inString = false
        var i = start
        while i < bytes.count {
            let b = bytes[i]
            if inString {
                if b == UInt8(ascii: "\\") { i += 1 } else if b == UInt8(ascii: "\"") { inString = false }
            } else if b == UInt8(ascii: "\"") {
                inString = true
            } else if b == UInt8(ascii: "[") || b == UInt8(ascii: "{") {
                depth += 1
            } else if b == UInt8(ascii: "]") || b == UInt8(ascii: "}") {
                depth -= 1
                if depth == 0 { break }
            }
            i += 1
        }
        guard depth == 0, i < bytes.count,
            let files = try? JSONDecoder().decode([Source].self, from: Data(bytes[start...i])), !files.isEmpty,
            let encoded = try? JSONEncoder().encode(files), let json = String(data: encoded, encoding: .utf8)
        else { return nil }
        // the encoder writes "/" as "\/", so no "</script>" can end the script early
        return json
    }

    /// Is this a relative path to a page below the document's folder, as a slot may name one?
    public static func isSlotPath(_ path: String) -> Bool {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.contains(":"), !path.utf8.contains(0) else { return false }
        guard !path.split(separator: "/").contains("..") else { return false }
        return ["html", "htm"].contains((path as NSString).pathExtension.lowercased())
    }

    // MARK: scanning

    private static func contains(_ bytes: [UInt8], _ text: String) -> Bool { find(bytes, text, from: 0) != nil }

    private static func hasScript(_ masked: [UInt8], outside template: (open: Range<Int>, close: Range<Int>)) -> Bool {
        contains(Array(masked[..<template.open.lowerBound]), "<script") || contains(Array(masked[template.close.upperBound...]), "<script")
    }

    /// Every `<script>…</script>` gone; a comment that mentions one stays.
    private static func withoutScripts(_ bytes: [UInt8]) -> [UInt8] {
        var out: [UInt8] = []
        var copied = 0
        var i = 0
        while i < bytes.count {
            guard bytes[i] == UInt8(ascii: "<") else { i += 1; continue }
            if matches(bytes, at: i, "<!--") {
                i = find(bytes, "-->", from: i + 4).map { $0 + 3 } ?? bytes.count
            } else if isTag(bytes, at: i, "<script") {
                out += bytes[copied..<i]
                let close = find(bytes, "</script", from: tagEnd(bytes, from: i))
                copied = close.map { tagEnd(bytes, from: $0) } ?? bytes.count
                i = copied
            } else {
                i += 1
            }
        }
        out += bytes[copied...]
        return out
    }

    /// The same bytes with what is not markup blanked out — comments and the insides of scripts and styles — so a `<template` in a
    /// string or a comment is not taken for a tag. Every offset stays where it was.
    private static func mask(_ bytes: [UInt8]) -> [UInt8] {
        var out = bytes
        var i = 0
        func blank(_ range: Range<Int>) { for j in range { out[j] = 32 } }
        while i < bytes.count {
            guard bytes[i] == UInt8(ascii: "<") else { i += 1; continue }
            if matches(bytes, at: i, "<!--") {
                let end = find(bytes, "-->", from: i + 4).map { $0 + 3 } ?? bytes.count
                blank(i..<end)
                i = end
            } else if let name = ["script", "style"].first(where: { isTag(bytes, at: i, "<" + $0) }) {
                let body = tagEnd(bytes, from: i)
                let end = find(bytes, "</" + name, from: body) ?? bytes.count
                blank(body..<end)
                i = max(end, i + 1)
            } else {
                i += 1
            }
        }
        return out
    }

    private static func matches(_ bytes: [UInt8], at i: Int, _ text: String) -> Bool {
        var j = i
        for c in text.utf8 {
            guard j < bytes.count else { return false }
            let b = bytes[j]
            let lower = b >= 65 && b <= 90 ? b + 32 : b
            guard lower == c else { return false }
            j += 1
        }
        return true
    }

    /// `text` at `i`, followed by the end of a tag name.
    private static func isTag(_ bytes: [UInt8], at i: Int, _ text: String) -> Bool {
        guard matches(bytes, at: i, text) else { return false }
        let next = i + text.utf8.count
        guard next < bytes.count else { return false }
        return [32, 9, 10, 13, 47, 62].contains(bytes[next])  // space, tab, newline, return, "/", ">"
    }

    private static func find(_ bytes: [UInt8], _ text: String, from: Int) -> Int? {
        var i = from
        while i < bytes.count {
            if matches(bytes, at: i, text) { return i }
            i += 1
        }
        return nil
    }

    /// The offset after the `>` that closes the tag starting at `i`; a `>` inside quotes does not.
    private static func tagEnd(_ bytes: [UInt8], from i: Int) -> Int {
        var quote: UInt8 = 0
        var j = i
        while j < bytes.count {
            let b = bytes[j]
            if quote != 0 {
                if b == quote { quote = 0 }
            } else if b == 34 || b == 39 {
                quote = b
            } else if b == 62 {
                return j + 1
            }
            j += 1
        }
        return bytes.count
    }

    /// The one outermost `<template>`; `nil` when there is none, more than one, or it never closes.
    private static func template(_ masked: [UInt8]) -> (open: Range<Int>, close: Range<Int>)? {
        var depth = 0
        var open: Range<Int>?
        var found: (open: Range<Int>, close: Range<Int>)?
        var i = 0
        while i < masked.count {
            guard masked[i] == UInt8(ascii: "<") else { i += 1; continue }
            if isTag(masked, at: i, "<template") {
                let end = tagEnd(masked, from: i)
                if depth == 0 {
                    if found != nil { return nil }
                    open = i..<end
                }
                depth += 1
                i = end
            } else if isTag(masked, at: i, "</template"), depth > 0 {
                let end = tagEnd(masked, from: i)
                depth -= 1
                if depth == 0, let open { found = (open, i..<end) }
                i = end
            } else {
                i += 1
            }
        }
        return depth == 0 ? found : nil
    }

    /// Outside the template there is nothing a browser would draw: only the document's skeleton, its head and scripts.
    private static func isFragment(_ masked: [UInt8], without template: (open: Range<Int>, close: Range<Int>)) -> Bool {
        var rest = String(decoding: masked[..<template.open.lowerBound] + masked[template.close.upperBound...], as: UTF8.self)
        for pattern in ["(?is)<title\\b[^>]*>.*?</title\\s*>", "(?i)</?(!doctype|html|head|body|meta|link|base|script|style)\\b[^>]*>"] {
            rest = rest.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
        }
        return rest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private struct Slot { var source: String; var start: Double; var end: Int }

    /// Every start tag that has the attribute, outside comments, scripts and styles.
    private static func tags(_ bytes: [UInt8], _ masked: [UInt8], with attribute: String) -> [(text: String, end: Int)] {
        var result: [(String, Int)] = []
        var i = 0
        while i < masked.count {
            guard masked[i] == UInt8(ascii: "<"), i + 1 < masked.count, isLetter(masked[i + 1]) else { i += 1; continue }
            let end = tagEnd(masked, from: i)
            let text = String(decoding: bytes[i..<end], as: UTF8.self)
            if value(attribute, in: text) != nil { result.append((text, end)) }
            i = end
        }
        return result
    }

    private static func isLetter(_ b: UInt8) -> Bool { (65...90).contains(b) || (97...122).contains(b) }

    private static func value(_ attribute: String, in tag: String) -> String? {
        let pattern = "(?i)\\s\(attribute)\\s*=\\s*(\"[^\"]*\"|'[^']*')"
        guard let range = tag.range(of: pattern, options: .regularExpression) else { return nil }
        let match = tag[range]
        guard let quote = match.firstIndex(where: { $0 == "\"" || $0 == "'" }) else { return nil }
        return String(match[match.index(after: quote)..<match.index(before: match.endIndex)])
    }

    private static func slotTags(_ bytes: [UInt8], _ masked: [UInt8]) -> [Slot] {
        tags(bytes, masked, with: "data-composition-src").compactMap { tag in
            guard let source = value("data-composition-src", in: tag.text), isSlotPath(source) else { return nil }
            let start = value("data-start", in: tag.text).map { Double($0) ?? -1 } ?? 0
            return Slot(source: source, start: start, end: tag.end)
        }
    }

    /// From the first element of the composition that names both sides.
    private static func canvas(_ bytes: [UInt8], _ masked: [UInt8]) -> Info {
        // a fragment's composition sits inside its template: the tags are read from the whole file
        for tag in tags(bytes, masked, with: "data-composition-id") {
            guard let width = value("data-width", in: tag.text).flatMap(Int.init), canvasRange.contains(width),
                let height = value("data-height", in: tag.text).flatMap(Int.init), canvasRange.contains(height)
            else { continue }
            return Info(width: width, height: height)
        }
        return Info()
    }
}
