using System.Globalization;

namespace SuperExplorer.Core;

/// <summary>
/// A spreadsheet file, opened: its sheet names, then one table at a time (<see cref="Table"/>). Both calls block, so call them off the
/// UI thread. Every failure is a <see cref="SheetException"/> with plain words in <see cref="SheetText.Message"/>.
/// </summary>
public sealed class SheetWorkbook : IDisposable
{
    private readonly SheetFormat format;
    private readonly SheetLimits limits;
    private SheetZip? zip;
    private SheetXlsx? xlsx;
    private List<SheetTable>? odsTables;
    private SheetCsv.Parsed? text;
    private string? textBody;
    private SheetTextEncoding encoding;
    private bool inputTruncated;
    private readonly string fileName;
    private readonly object gate = new(); // one reader of the open file at a time

    public IReadOnlyList<string> SheetNames { get; private set; } = [];
    /// <summary>CSV / TSV only, once the first table is read.</summary>
    public char? Delimiter => text?.Delimiter;
    /// <summary>CSV / TSV only: the encoding the bytes were read as.</summary>
    public SheetTextEncoding? Encoding => format.IsPlainText() ? encoding : null;
    public SheetFormat Format => format;

    private SheetWorkbook(SheetFormat format, SheetLimits limits, string fileName)
    {
        this.format = format;
        this.limits = limits;
        this.fileName = fileName;
    }

    public static SheetWorkbook Open(string path, SheetFormat format, CultureInfo? culture = null, CancellationToken cancel = default, SheetLimits? limits = null)
    {
        culture ??= CultureInfo.CurrentCulture;
        if (!format.IsReadable()) throw new SheetException(SheetErrorKind.Unsupported);
        limits ??= format.IsPlainText() ? SheetLimits.Text : SheetLimits.Xml;
        var name = Path.GetFileNameWithoutExtension(path);
        var book = new SheetWorkbook(format, limits, name);
        FileStream stream;
        try
        {
            stream = new FileStream(PathUtil.ForApi(path), FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete, 4096);
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or NotSupportedException) { throw new SheetException(SheetErrorKind.Unreadable, error.Message); }
        try
        {
            // only a regular file: a pipe would wait for a writer for good
            if (stream.Length < 0 || !stream.CanSeek) throw new SheetException(SheetErrorKind.Unreadable);
            cancel.ThrowIfCancellationRequested();
            if (format.IsPlainText())
            {
                var want = (int)Math.Min(stream.Length, limits.MaxSheetBytes);
                var bytes = new byte[want];
                stream.ReadExactly(bytes);
                book.inputTruncated = stream.Length > limits.MaxSheetBytes;
                var decoded = SheetTextDecoding.Decode(bytes, book.inputTruncated);
                book.textBody = decoded.Text;
                book.encoding = decoded.Encoding;
                book.SheetNames = [name];
                stream.Dispose();
            }
            else
            {
                book.zip = SheetZip.Open(stream); // owns the stream now
                if (format == SheetFormat.Xlsx)
                {
                    book.xlsx = new SheetXlsx(book.zip, limits, culture);
                    book.SheetNames = book.xlsx.SheetNames;
                }
                else
                {
                    book.odsTables = SheetOds.Read(book.zip, limits, cancel);
                    book.SheetNames = book.odsTables.Select(t => t.Name).ToList();
                }
            }
        }
        catch (EndOfStreamException) { stream.Dispose(); throw new SheetException(SheetErrorKind.Damaged); }
        catch (IOException error) { stream.Dispose(); throw new SheetException(SheetErrorKind.Unreadable, error.Message); }
        catch { stream.Dispose(); book.Dispose(); throw; }
        return book;
    }

    public SheetTable Table(int index, CancellationToken cancel = default)
    {
        if (index < 0 || index >= SheetNames.Count) throw new SheetException(SheetErrorKind.Damaged, "no such sheet");
        cancel.ThrowIfCancellationRequested();
        lock (gate) return ReadTable(index, cancel);
    }

    private SheetTable ReadTable(int index, CancellationToken cancel)
    {
        if (format.IsPlainText())
        {
            text ??= SheetCsv.Parse(textBody!, fileName, format == SheetFormat.Tsv ? '\t' : null, limits, inputTruncated, cancel);
            return text.Table;
        }
        return format == SheetFormat.Xlsx ? xlsx!.Table(index, cancel) : odsTables![index];
    }

    public void Dispose() { lock (gate) zip?.Dispose(); }
}
