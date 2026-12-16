using System.Text;

namespace SuperExplorer.Core;

/// <summary>
/// A shared formula in an .xlsx is written once, on its first cell; the cells that share it carry only <c>si</c>. Showing <c>C3*12</c>
/// for the cell under <c>C2*12</c> means moving every relative reference by the distance between the two cells. Text in quotes and
/// quoted sheet names are left alone, <c>$</c> pins a part, and a name followed by <c>(</c> is a function, not a cell.
/// </summary>
public static class SheetFormulaShift
{
    public static string Shift(string formula, int rows, int columns)
    {
        if (rows == 0 && columns == 0) return formula;
        var output = new StringBuilder();
        var i = 0;
        static bool Letter(char c) => c is >= 'A' and <= 'Z' or >= 'a' and <= 'z';
        static bool Digit(char c) => c is >= '0' and <= '9';
        static bool NameChar(char c) => Letter(c) || Digit(c) || c is '_' or '.';

        while (i < formula.Length)
        {
            var c = formula[i];
            if (c is '"' or '\'')
            {
                output.Append(c);
                i++;
                while (i < formula.Length)
                {
                    output.Append(formula[i]);
                    if (formula[i] == c)
                    {
                        if (i + 1 < formula.Length && formula[i + 1] == c) { output.Append(formula[i + 1]); i += 2; continue; }
                        i++;
                        break;
                    }
                    i++;
                }
                continue;
            }
            var previousIsName = i > 0 && NameChar(formula[i - 1]);
            if (!previousIsName && (Letter(c) || c == '$'))
            {
                var j = i;
                var columnAbsolute = formula[j] == '$';
                if (columnAbsolute) j++;
                var letterStart = j;
                while (j < formula.Length && Letter(formula[j])) j++;
                var letters = j - letterStart;
                var rowAbsolute = false;
                var k = j;
                if (k < formula.Length && formula[k] == '$') { rowAbsolute = true; k++; }
                var digitStart = k;
                while (k < formula.Length && Digit(formula[k])) k++;
                var digits = k - digitStart;
                var followedByName = k < formula.Length && (NameChar(formula[k]) || formula[k] == '(');
                if (letters is >= 1 and <= 3 && digits is >= 1 and <= 7 && !followedByName
                    && SheetColumns.Address(formula[letterStart..j] + "1") is { } address && int.Parse(formula[digitStart..k]) is var rowNumber and >= 1)
                {
                    var column = columnAbsolute ? address.Column : Math.Max(0, address.Column + columns);
                    var row = rowAbsolute ? rowNumber : Math.Max(1, rowNumber + rows);
                    output.Append(columnAbsolute ? "$" : "").Append(SheetColumns.Letters(column)).Append(rowAbsolute ? "$" : "").Append(row);
                    i = k;
                    continue;
                }
            }
            output.Append(c);
            i++;
        }
        return output.ToString();
    }
}
