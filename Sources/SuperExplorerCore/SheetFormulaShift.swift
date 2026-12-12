import Foundation

/// A shared formula in an .xlsx is written once, on its first cell; the cells that share it carry only `si`. Showing "=C3*12" for
/// the cell under "=C2*12" means moving every relative reference by the distance between the two cells, which is all this does —
/// text in quotes and sheet names in quotes are left alone, `$` pins a part, and a name followed by `(` is a function, not a cell.
public enum SheetFormulaShift {
    public static func shift(_ formula: String, rows: Int, columns: Int) -> String {
        if rows == 0, columns == 0 { return formula }
        let chars = Array(formula.unicodeScalars)
        var out = String.UnicodeScalarView()
        var i = 0

        func isLetter(_ c: Unicode.Scalar) -> Bool { (c.value >= 65 && c.value <= 90) || (c.value >= 97 && c.value <= 122) }
        func isDigit(_ c: Unicode.Scalar) -> Bool { c.value >= 48 && c.value <= 57 }
        func isNameCharacter(_ c: Unicode.Scalar) -> Bool { isLetter(c) || isDigit(c) || c == "_" || c == "." }

        while i < chars.count {
            let c = chars[i]
            if c == "\"" || c == "'" {
                // a string or a quoted sheet name: copied as it is (a doubled quote is an escaped one)
                out.append(c)
                i += 1
                while i < chars.count {
                    out.append(chars[i])
                    if chars[i] == c {
                        if i + 1 < chars.count, chars[i + 1] == c {
                            out.append(chars[i + 1])
                            i += 2
                            continue
                        }
                        i += 1
                        break
                    }
                    i += 1
                }
                continue
            }
            // a possible reference: [$]LETTERS[$]DIGITS, not inside a longer name
            let previousIsName = i > 0 && isNameCharacter(chars[i - 1])
            if !previousIsName, isLetter(c) || c == "$" {
                var j = i
                let columnAbsolute = chars[j] == "$"
                if columnAbsolute { j += 1 }
                let letterStart = j
                while j < chars.count, isLetter(chars[j]) { j += 1 }
                let letters = j - letterStart
                var rowAbsolute = false
                var k = j
                if k < chars.count, chars[k] == "$" {
                    rowAbsolute = true
                    k += 1
                }
                let digitStart = k
                while k < chars.count, isDigit(chars[k]) { k += 1 }
                let digits = k - digitStart
                let followedByName = k < chars.count && (isNameCharacter(chars[k]) || chars[k] == "(")
                if letters >= 1, letters <= 3, digits >= 1, digits <= 7, !followedByName {
                    let letterText = String(String.UnicodeScalarView(chars[letterStart..<j]))
                    let rowNumber = Int(String(String.UnicodeScalarView(chars[digitStart..<k]))) ?? 0
                    if let address = SheetColumns.address(of: letterText + "1"), rowNumber >= 1 {
                        let column = columnAbsolute ? address.column : max(0, address.column + columns)
                        let row = rowAbsolute ? rowNumber : max(1, rowNumber + rows)
                        out.append(contentsOf: (columnAbsolute ? "$" : "").unicodeScalars)
                        out.append(contentsOf: SheetColumns.letters(column).unicodeScalars)
                        out.append(contentsOf: (rowAbsolute ? "$" : "").unicodeScalars)
                        out.append(contentsOf: String(row).unicodeScalars)
                        i = k
                        continue
                    }
                }
            }
            out.append(c)
            i += 1
        }
        return String(out)
    }
}
