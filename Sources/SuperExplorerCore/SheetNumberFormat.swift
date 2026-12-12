import Foundation

// Excel number formats, read for DISPLAY only: a number cell shows what Excel would show for it (`#,##0.00`, `0%`, a date in
// whichever of the two date systems the workbook uses) from the cached value the file carries. Nothing is ever calculated.
//
// The strategy is to translate the format code into what the system formatters take — an ICU `NumberFormatter` pattern for
// numbers, a `DateFormatter` pattern for dates — so grouping and decimal separators and month names come from the user's locale.

/// One Excel format code, classified and translated once.
public struct SheetNumberFormat: Sendable, Equatable {
    enum Kind: Sendable, Equatable {
        /// Excel's General: up to ten significant digits, no grouping.
        case general
        /// Numbers: one ICU pattern per Excel section (positive; negative; zero), `scale` = a trailing comma divides by 1,000.
        case number(sections: [NumberSection])
        /// A date and / or time: a `DateFormatter` pattern, or a template the locale fills (Excel's "short date" built-ins).
        case date(pattern: String, isTemplate: Bool)
        /// `[h]:mm:ss`, `[m]:ss`: a duration that does not wrap at 24 hours.
        case elapsed(Elapsed)
    }

    struct NumberSection: Sendable, Equatable {
        /// An ICU decimal pattern, or `nil` for a section that is only text ("Yes").
        var pattern: String?
        var literal: String
        var scale: Double
    }

    struct Elapsed: Sendable, Equatable {
        enum Unit: Sendable { case hours, minutes }
        var unit: Unit
        var padding: Int
        var seconds: Bool
    }

    public let code: String
    let kind: Kind

    public init(code: String) {
        self.code = code
        kind = Self.classify(code)
    }

    /// Excel's built-in format ids (the ones a style refers to without spelling out a code). `nil` = General.
    public static func builtin(id: Int) -> SheetNumberFormat? {
        switch id {
        case 0: return nil
        case 14, 27...31, 36, 50...58: return SheetNumberFormat(kind: .date(pattern: "yMd", isTemplate: true), code: "built-in \(id)")
        case 22: return SheetNumberFormat(kind: .date(pattern: "yMdjmm", isTemplate: true), code: "built-in 22")
        default:
            guard let code = builtinCodes[id] else { return nil }
            return SheetNumberFormat(code: code)
        }
    }

    private init(kind: Kind, code: String) {
        self.kind = kind
        self.code = code
    }

    static let builtinCodes: [Int: String] = [
        1: "0", 2: "0.00", 3: "#,##0", 4: "#,##0.00", 9: "0%", 10: "0.00%", 11: "0.00E+00", 12: "# ?/?", 13: "# ??/??",
        15: "d-mmm-yy", 16: "d-mmm", 17: "mmm-yy", 18: "h:mm AM/PM", 19: "h:mm:ss AM/PM", 20: "h:mm", 21: "h:mm:ss",
        37: "#,##0 ;(#,##0)", 38: "#,##0 ;[Red](#,##0)", 39: "#,##0.00;(#,##0.00)", 40: "#,##0.00;[Red](#,##0.00)",
        41: "#,##0", 42: "#,##0", 43: "#,##0.00", 44: "#,##0.00", 45: "mm:ss", 46: "[h]:mm:ss", 47: "mm:ss.0", 48: "##0.0E+0",
        49: "General",
    ]

    /// Is this a date / time format (so a number in it is a point in time, right-aligned)?
    public var isDate: Bool {
        switch kind {
        case .date, .elapsed: true
        default: false
        }
    }

    // MARK: classifying a code

    private static func classify(_ code: String) -> Kind {
        let sections = splitSections(code)
        guard let first = sections.first else { return .general }
        let bare = stripDecorations(first)
        if bare.isEmpty || bare.caseInsensitiveCompare("general") == .orderedSame || bare == "@" { return .general }
        if let elapsed = elapsed(in: first) { return .elapsed(elapsed) }
        if isDateCode(first), let pattern = datePattern(from: first) { return .date(pattern: pattern, isTemplate: false) }
        if bare.lowercased().contains("general") { return .general }
        if bare.contains("/"), bare.contains("?") { return .general }  // a fraction ("# ?/?"): shown as its decimal value
        return .number(sections: sections.prefix(3).map(numberSection(from:)))
    }

    /// Sections split on `;` outside quotes and brackets (at most four: positive; negative; zero; text).
    static func splitSections(_ code: String) -> [String] {
        var sections: [String] = []
        var current = ""
        var inQuotes = false
        var bracketDepth = 0
        var escaped = false
        for ch in code {
            if escaped {
                current.append(ch)
                escaped = false
            } else if ch == "\\" {
                current.append(ch)
                escaped = true
            } else if ch == "\"" {
                inQuotes.toggle()
                current.append(ch)
            } else if !inQuotes, ch == "[" {
                bracketDepth += 1
                current.append(ch)
            } else if !inQuotes, ch == "]" {
                bracketDepth = max(0, bracketDepth - 1)
                current.append(ch)
            } else if ch == ";", !inQuotes, bracketDepth == 0 {
                sections.append(current)
                current = ""
            } else {
                current.append(ch)
            }
        }
        sections.append(current)
        return Array(sections.prefix(4))
    }

    /// The code without quoted text, escaped characters, `_x` / `*x` padding and `[…]` groups — what is left decides its kind.
    private static func stripDecorations(_ section: String) -> String {
        var out = ""
        var chars = section.makeIterator()
        while let ch = chars.next() {
            switch ch {
            case "\"":
                while let inner = chars.next(), inner != "\"" {}
            case "\\", "_", "*":
                _ = chars.next()
            case "[":
                var content = ""
                while let inner = chars.next(), inner != "]" { content.append(inner) }
                let lower = content.lowercased()
                if !lower.isEmpty, lower.allSatisfy({ $0 == "h" }) || lower.allSatisfy({ $0 == "m" }) || lower.allSatisfy({ $0 == "s" }) {
                    out.append("[" + lower + "]")
                }
            default:
                out.append(ch)
            }
        }
        return out
    }

    private static func isDateCode(_ section: String) -> Bool {
        let bare = stripDecorations(section).lowercased().replacingOccurrences(of: "general", with: "")
        if bare.contains("am/pm") || bare.contains("a/p") { return true }
        var sawScientific = false
        for (index, ch) in bare.enumerated() {
            switch ch {
            case "y", "d", "h", "s", "m": if !sawScientific { return true }
            case "e":
                // "E+" / "E-" after a digit placeholder is scientific notation, not an era
                let chars = Array(bare)
                if index + 1 < chars.count, chars[index + 1] == "+" || chars[index + 1] == "-" { sawScientific = true }
            default: break
            }
        }
        return false
    }

    // MARK: dates

    private enum DateToken {
        case literal(String)
        case field(Character, Int)  // y m d h s (lower case) and how many were written
        case ampm
        case fraction(Int)
    }

    private static func dateTokens(_ section: String) -> [DateToken] {
        var tokens: [DateToken] = []
        let chars = Array(section)
        var i = 0
        func appendLiteral(_ text: String) {
            if case .literal(let previous)? = tokens.last {
                tokens.removeLast()
                tokens.append(.literal(previous + text))
            } else {
                tokens.append(.literal(text))
            }
        }
        while i < chars.count {
            let ch = chars[i]
            switch ch {
            case "\"":
                var text = ""
                i += 1
                while i < chars.count, chars[i] != "\"" {
                    text.append(chars[i])
                    i += 1
                }
                appendLiteral(text)
            case "\\":
                if i + 1 < chars.count { appendLiteral(String(chars[i + 1])) }
                i += 1
            case "_":
                appendLiteral(" ")
                i += 1
            case "*":
                i += 1
            case "[":
                var content = ""
                i += 1
                while i < chars.count, chars[i] != "]" {
                    content.append(chars[i])
                    i += 1
                }
                if content.hasPrefix("$") {
                    // [$€-407]: the currency symbol before the dash
                    let symbol = content.dropFirst().prefix { $0 != "-" }
                    if !symbol.isEmpty { appendLiteral(String(symbol)) }
                }
            case "y", "Y", "m", "M", "d", "D", "h", "H", "s", "S":
                let lower = Character(ch.lowercased())
                var count = 1
                while i + 1 < chars.count, Character(chars[i + 1].lowercased()) == lower {
                    count += 1
                    i += 1
                }
                tokens.append(.field(lower, count))
            case "a", "A":
                let rest = String(chars[i...].prefix(5)).lowercased()
                if rest.hasPrefix("am/pm") {
                    tokens.append(.ampm)
                    i += 4
                } else if rest.hasPrefix("a/p") {
                    tokens.append(.ampm)
                    i += 2
                } else {
                    appendLiteral(String(ch))
                }
            case ".":
                var zeros = 0
                var j = i + 1
                while j < chars.count, chars[j] == "0" {
                    zeros += 1
                    j += 1
                }
                if zeros > 0, case .field("s", _)? = tokens.last {
                    tokens.append(.fraction(zeros))
                    i = j - 1
                } else {
                    appendLiteral(".")
                }
            default:
                appendLiteral(String(ch))
            }
            i += 1
        }
        return tokens
    }

    /// The `DateFormatter` pattern for a date format code, or `nil` when there is no date field in it.
    private static func datePattern(from section: String) -> String? {
        let tokens = dateTokens(section)
        let hasAMPM = tokens.contains { if case .ampm = $0 { true } else { false } }
        // `m` is the minute when it sits next to hours or seconds, else the month
        let fields: [(index: Int, letter: Character)] = tokens.enumerated().compactMap { index, token in
            if case .field(let letter, _) = token { (index, letter) } else { nil }
        }
        var pattern = ""
        var sawField = false
        for (index, token) in tokens.enumerated() {
            switch token {
            case .literal(let text):
                pattern += icuLiteral(text)
            case .ampm:
                pattern += "a"
            case .fraction(let digits):
                pattern += "." + String(repeating: "S", count: digits)
            case .field(let letter, let count):
                sawField = true
                switch letter {
                case "y": pattern += count <= 2 ? "yy" : "yyyy"
                case "d": pattern += count == 1 ? "d" : count == 2 ? "dd" : count == 3 ? "EEE" : "EEEE"
                case "h": pattern += hasAMPM ? (count == 1 ? "h" : "hh") : (count == 1 ? "H" : "HH")
                case "s": pattern += count == 1 ? "s" : "ss"
                default:  // m
                    let position = fields.firstIndex { $0.index == index } ?? 0
                    let previous = position > 0 ? fields[position - 1].letter : nil
                    let next = position + 1 < fields.count ? fields[position + 1].letter : nil
                    if previous == "h" || next == "s" {
                        pattern += count == 1 ? "m" : "mm"
                    } else {
                        pattern += count == 1 ? "M" : count == 2 ? "MM" : count == 3 ? "MMM" : count == 4 ? "MMMM" : "MMMMM"
                    }
                }
            }
        }
        return sawField ? pattern : nil
    }

    /// `[h]:mm:ss`, `[hh]:mm`, `[m]:ss`: a duration.
    private static func elapsed(in section: String) -> Elapsed? {
        let bare = stripDecorations(section).lowercased()
        guard bare.hasPrefix("[h") || bare.hasPrefix("[m") else { return nil }
        let unit: Elapsed.Unit = bare.hasPrefix("[h") ? .hours : .minutes
        guard let close = bare.firstIndex(of: "]") else { return nil }
        let padding = bare.distance(from: bare.startIndex, to: close) - 1
        let rest = bare[bare.index(after: close)...]
        return Elapsed(unit: unit, padding: max(1, padding), seconds: unit == .minutes ? true : rest.contains("s"))
    }

    /// `text` as a literal in a `DateFormatter` / ICU pattern.
    private static func icuLiteral(_ text: String) -> String {
        guard !text.isEmpty else { return "" }
        return "'" + text.replacingOccurrences(of: "'", with: "''") + "'"
    }

    // MARK: numbers

    private static func numberSection(from section: String) -> NumberSection {
        let chars = Array(section)
        var pattern = ""
        var placeholders = 0
        var scaleCommas = 0
        var literal = ""
        var pending = ""  // literal text waiting to be written as ONE quoted run (two adjacent quoted runs would read as an escaped quote)
        var i = 0
        func isPlaceholder(_ c: Character) -> Bool { c == "0" || c == "#" || c == "?" }
        func flush() {
            if !pending.isEmpty { pattern += icuLiteral(pending) }
            pending = ""
        }
        func add(literal text: String) {
            pending += text
            literal += text
        }
        func add(pattern text: String) {
            flush()
            pattern += text
        }
        while i < chars.count {
            let ch = chars[i]
            switch ch {
            case "0", "#", "?":
                add(pattern: ch == "?" ? "#" : String(ch))
                placeholders += 1
            case ".":
                if i + 1 < chars.count, isPlaceholder(chars[i + 1]) { add(pattern: ".") }
            case ",":
                var j = i
                while j < chars.count, chars[j] == "," { j += 1 }
                let commas = j - i
                if j < chars.count, isPlaceholder(chars[j]), placeholders > 0 {
                    add(pattern: ",")  // a thousands separator between placeholders
                } else if placeholders > 0 {
                    scaleCommas += commas  // after the last placeholder: divide by 1,000 each
                } else {
                    add(literal: String(repeating: ",", count: commas))
                }
                i = j - 1
            case "%":
                add(pattern: "%")
            case "E", "e":
                if i + 1 < chars.count, chars[i + 1] == "+" || chars[i + 1] == "-", placeholders > 0 {
                    var exponent = "E" + String(chars[i + 1])
                    i += 1
                    while i + 1 < chars.count, chars[i + 1] == "0" {
                        exponent.append("0")
                        i += 1
                    }
                    add(pattern: exponent)
                } else {
                    add(literal: String(ch))
                }
            case "\"":
                var text = ""
                i += 1
                while i < chars.count, chars[i] != "\"" {
                    text.append(chars[i])
                    i += 1
                }
                add(literal: text)
            case "\\":
                if i + 1 < chars.count { add(literal: String(chars[i + 1])) }
                i += 1
            case "_":
                add(literal: " ")
                i += 1
            case "*":
                i += 1
            case "[":
                var content = ""
                i += 1
                while i < chars.count, chars[i] != "]" {
                    content.append(chars[i])
                    i += 1
                }
                if content.hasPrefix("$") {
                    let symbol = String(content.dropFirst().prefix { $0 != "-" })
                    if !symbol.isEmpty { add(literal: symbol) }
                }
            case "@":
                break
            default:
                add(literal: String(ch))
            }
            i += 1
        }
        flush()
        let scale = scaleCommas > 0 ? pow(1000, Double(scaleCommas)) : 1
        return NumberSection(pattern: placeholders > 0 ? pattern : nil, literal: literal, scale: scale)
    }
}

/// Turns a cached cell value into the text its number format shows. Not `Sendable`: it caches `NumberFormatter`s and
/// `DateFormatter`s, so make one per read and keep it on that thread.
public final class SheetValueFormatter {
    private let date1904: Bool
    private let locale: Locale
    private var numberFormatters: [String: NumberFormatter] = [:]
    private var dateFormatters: [String: DateFormatter] = [:]
    private let decimalSeparator: String

    public init(date1904: Bool, locale: Locale = .current) {
        self.date1904 = date1904
        self.locale = locale
        decimalSeparator = locale.decimalSeparator ?? "."
    }

    /// The text for `value` in `format` (`nil` = General).
    public func string(for value: Double, format: SheetNumberFormat?) -> String {
        guard value.isFinite else { return "#NUM!" }
        guard let format else { return general(value) }
        switch format.kind {
        case .general:
            return general(value)
        case .number(let sections):
            return number(value, sections: sections)
        case .date(let pattern, let isTemplate):
            // Excel has no date before its epoch or after 9999-12-31 (it fills the cell with #####): show the number itself
            guard value >= 0, value < Self.maxDateSerial else { return general(value) }
            return date(value, pattern: pattern, isTemplate: isTemplate)
        case .elapsed(let elapsed):
            // (and a duration of 1e300 days must never reach an Int)
            guard abs(value) < Self.maxDateSerial else { return general(value) }
            return duration(value, elapsed)
        }
    }

    /// The first serial number past 9999-12-31, Excel's last day.
    static let maxDateSerial = 2_958_466.0

    // MARK: General

    /// Excel's General: whole numbers as they are, others to ten significant digits, very large or small in scientific form.
    public func general(_ value: Double) -> String {
        if value == 0 { return "0" }
        let magnitude = abs(value)
        if value == value.rounded(), magnitude < 1e11 { return String(Int64(value)) }
        var text: String
        if magnitude >= 1e11 || magnitude < 1e-4 {
            text = String(format: "%.5E", value)
            // 1.20000E+15 → 1.2E+15
            if let e = text.firstIndex(of: "E") {
                var mantissa = String(text[..<e])
                let exponent = String(text[e...])
                if mantissa.contains(".") {
                    while mantissa.hasSuffix("0") { mantissa.removeLast() }
                    if mantissa.hasSuffix(".") { mantissa.removeLast() }
                }
                text = mantissa + exponent
            }
        } else {
            text = String(format: "%.10g", value)
        }
        return decimalSeparator == "." ? text : text.replacingOccurrences(of: ".", with: decimalSeparator)
    }

    // MARK: numbers

    private func number(_ value: Double, sections: [SheetNumberFormat.NumberSection]) -> String {
        let section: SheetNumberFormat.NumberSection
        var useNegativePattern = false
        if value < 0, sections.count >= 2 {
            section = sections[1]
            useNegativePattern = true
        } else if value == 0, sections.count >= 3 {
            section = sections[2]
        } else {
            section = sections[0]
        }
        guard let pattern = section.pattern else { return section.literal }  // a text-only section ("Yes")
        let formatter = numberFormatter(pattern)
        let scaled = (useNegativePattern ? abs(value) : value) / section.scale
        return formatter.string(from: NSNumber(value: scaled)) ?? general(value)
    }

    private func numberFormatter(_ pattern: String) -> NumberFormatter {
        if let cached = numberFormatters[pattern] { return cached }
        let formatter = NumberFormatter()
        formatter.locale = locale
        formatter.numberStyle = .decimal
        formatter.roundingMode = .halfUp  // Excel rounds half away from zero, ICU's default is half-even
        formatter.positiveFormat = pattern
        numberFormatters[pattern] = formatter
        return formatter
    }

    // MARK: dates

    private func date(_ serial: Double, pattern: String, isTemplate: Bool) -> String {
        let key = (isTemplate ? "t:" : "p:") + pattern
        let formatter: DateFormatter
        if let cached = dateFormatters[key] {
            formatter = cached
        } else {
            formatter = DateFormatter()
            formatter.locale = locale
            formatter.calendar = Calendar(identifier: .gregorian)
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = isTemplate ? DateFormatter.dateFormat(fromTemplate: pattern, options: 0, locale: locale) ?? pattern : pattern
            dateFormatters[key] = formatter
        }
        return formatter.string(from: Self.date(fromSerial: serial, date1904: date1904))
    }

    /// An Excel serial number as a moment (UTC; a workbook has no time zone). Days before 1900-03-01 are shifted by Excel's
    /// phantom 1900-02-29 so 1 is 1900-01-01 and 61 is 1900-03-01.
    public static func date(fromSerial serial: Double, date1904: Bool) -> Date {
        let daysFromUnixEpoch: Double
        if date1904 {
            daysFromUnixEpoch = serial - 24107
        } else if serial < 61 {
            daysFromUnixEpoch = min(serial, 59.999) - 25568
        } else {
            daysFromUnixEpoch = serial - 25569
        }
        // to the millisecond: 0.1 + 0.2 days must not show 07:11:59.999
        let seconds = (daysFromUnixEpoch * 86_400_000).rounded() / 1000
        return Date(timeIntervalSince1970: seconds)
    }

    private func duration(_ value: Double, _ elapsed: SheetNumberFormat.Elapsed) -> String {
        let negative = value < 0
        let totalSeconds = Int((abs(value) * 86_400).rounded())
        let sign = negative ? "-" : ""
        func two(_ n: Int) -> String { n < 10 ? "0\(n)" : "\(n)" }
        func padded(_ n: Int, _ width: Int) -> String {
            let s = "\(n)"
            return s.count >= width ? s : String(repeating: "0", count: width - s.count) + s
        }
        switch elapsed.unit {
        case .hours:
            let hours = totalSeconds / 3600, minutes = totalSeconds % 3600 / 60, seconds = totalSeconds % 60
            return sign + padded(hours, elapsed.padding) + ":" + two(minutes) + (elapsed.seconds ? ":" + two(seconds) : "")
        case .minutes:
            return sign + padded(totalSeconds / 60, elapsed.padding) + ":" + two(totalSeconds % 60)
        }
    }
}
