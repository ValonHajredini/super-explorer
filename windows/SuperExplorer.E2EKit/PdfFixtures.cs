using System.IO.Compression;
using System.Security.Cryptography;
using System.Text;

namespace SuperExplorer.E2EKit;

/// <summary>
/// Writes PDF files byte by byte for tests: plain text pages, link annotations of every kind (the hostile ones too), a locked file
/// (RC4-128 or AES-128, the standard security handler), the "modern" layout (object streams and a cross-reference stream) and a huge
/// page count. Pure .NET: Core's unit tests include this very file.
/// </summary>
public sealed class PdfFixture
{
    /// <summary>A link annotation: a rectangle (PDF points, y up) and what it asks for (<c>URI</c>, <c>Launch</c>, <c>JavaScript</c>, <c>GoToR</c>, <c>Named</c>, <c>GoTo</c>).</summary>
    public sealed record Link(double X, double Y, double Width, double Height, string Kind, string Text = "");

    private sealed record Page(string[] Lines, Link[] Links, double Width, double Height, int Rotate);

    private readonly List<Page> pages = [];
    private bool modern;
    private bool javaScriptOnOpen;
    private string? userPassword;
    private bool aes;
    private string? title;
    private long padding;

    public PdfFixture AddPage(string[] lines, Link[]? links = null, double width = 612, double height = 792, int rotate = 0)
    {
        pages.Add(new Page(lines, links ?? [], width, height, rotate));
        return this;
    }

    /// <summary>Object streams, a cross-reference stream and deflated content, as most PDFs written today.</summary>
    public PdfFixture Modern() { modern = true; return this; }

    /// <summary>A /OpenAction and a page /AA that would run a script if anybody ran it.</summary>
    public PdfFixture ScriptsOnOpen() { javaScriptOnOpen = true; return this; }

    /// <summary>Locks the file: the standard security handler, user password <paramref name="password"/> (RC4-128, or AES-128).</summary>
    public PdfFixture Locked(string password, bool useAes = false) { userPassword = password; aes = useAes; return this; }

    /// <summary>An unused object of about this many bytes (a file over the in-memory limit, a big scan).</summary>
    public PdfFixture Pad(long bytes) { padding = bytes; return this; }

    public PdfFixture Title(string value) { title = value; return this; }

    /// <summary>A document of <paramref name="count"/> pages, each with a line "Page N of count" and one more line of text.</summary>
    public static byte[] Pages(int count, string? lineOnEveryPage = null)
    {
        var fixture = new PdfFixture().Modern();
        for (var i = 1; i <= count; i++) fixture.AddPage([$"Page {i} of {count}", lineOnEveryPage ?? "ordinary text"]);
        return fixture.Build();
    }

    // MARK: writing

    private static readonly byte[] PasswordPadding =
    [
        0x28, 0xBF, 0x4E, 0x5E, 0x4E, 0x75, 0x8A, 0x41, 0x64, 0x00, 0x4E, 0x56, 0xFF, 0xFA, 0x01, 0x08,
        0x2E, 0x2E, 0x00, 0xB6, 0xD0, 0x68, 0x3E, 0x80, 0x2F, 0x0C, 0xA9, 0xFE, 0x64, 0x53, 0x69, 0x7A,
    ];

    private byte[]? fileKey;
    private (int Number, int Blocks, byte[] Junk)? padObject;

    public byte[] Build()
    {
        if (pages.Count == 0) AddPage(["empty"]);
        var objects = new SortedDictionary<int, byte[]>();
        var streamObjects = new HashSet<int>();
        var next = 4;
        var pageNumbers = new List<int>();
        var id = FirstId;
        int encryptNumber = 0;
        if (userPassword != null) encryptNumber = next++;

        // the objects of a page: page, content, annotations
        var inObjectStream = new List<(int Number, string Body)>();
        void Put(int number, string body, bool compressible)
        {
            if (modern && compressible && userPassword == null) inObjectStream.Add((number, body));
            else objects[number] = Encoding.Latin1.GetBytes(body);
        }

        string S(int number, string text) => HexString(Encrypt(Encoding.Latin1.GetBytes(text), number));

        var pageObjects = new List<int>();
        foreach (var _ in pages) pageObjects.Add(next++);
        for (var index = 0; index < pages.Count; index++)
        {
            var page = pages[index];
            var pageNumber = pageObjects[index];
            var contentNumber = next++;
            var content = new StringBuilder("BT /F1 12 Tf 72 " + (page.Height - 72).ToString("0") + " Td 14 TL\n");
            foreach (var line in page.Lines) content.Append('(').Append(Escape(line)).Append(") Tj T*\n");
            content.Append("ET\n");
            var contentBytes = Encoding.Latin1.GetBytes(content.ToString());
            if (modern) contentBytes = Deflate(contentBytes);
            contentBytes = Encrypt(contentBytes, contentNumber);
            var head = $"<< /Length {contentBytes.Length}{(modern ? " /Filter /FlateDecode" : "")} >>";
            objects[contentNumber] = Concat(Encoding.Latin1.GetBytes($"{head}\nstream\n"), contentBytes, Encoding.Latin1.GetBytes("\nendstream"));
            streamObjects.Add(contentNumber);

            var annotations = new List<int>();
            foreach (var link in page.Links)
            {
                var number = next++;
                annotations.Add(number);
                var action = link.Kind switch
                {
                    "URI" => $"/A << /S /URI /URI {S(number, link.Text)} >>",
                    "Launch" => $"/A << /S /Launch /F {S(number, link.Text)} >>",
                    "JavaScript" => $"/A << /S /JavaScript /JS {S(number, link.Text)} >>",
                    "GoToR" => $"/A << /S /GoToR /F {S(number, link.Text)} /D [0 /Fit] >>",
                    "Named" => "/A << /S /Named /N /Print >>",
                    _ => $"/Dest [{pageObjects[0]} 0 R /Fit]",
                };
                var rect = $"[{link.X:0.##} {link.Y:0.##} {link.X + link.Width:0.##} {link.Y + link.Height:0.##}]";
                Put(number, $"<< /Type /Annot /Subtype /Link /Rect {rect} /Border [0 0 0] {action} >>", compressible: false);
            }
            var annots = annotations.Count > 0 ? $" /Annots [{string.Join(' ', annotations.Select(a => $"{a} 0 R"))}]" : "";
            var rotate = page.Rotate != 0 ? $" /Rotate {page.Rotate}" : "";
            var actions = javaScriptOnOpen ? $" /AA << /O << /S /JavaScript /JS {S(pageNumber, "app.alert('page opened')")} >> >>" : "";
            Put(pageNumber, $"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 {page.Width:0.##} {page.Height:0.##}]{rotate} /Contents {contentNumber} 0 R " +
                            $"/Resources << /Font << /F1 3 0 R >> >>{annots}{actions} >>", compressible: true);
            pageNumbers.Add(pageNumber);
        }

        Put(3, "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>", compressible: true);
        var openAction = javaScriptOnOpen ? $" /OpenAction << /S /JavaScript /JS {S(1, "app.alert('opened')")} >>" : "";
        Put(1, $"<< /Type /Catalog /Pages 2 0 R{openAction} >>", compressible: true);
        Put(2, $"<< /Type /Pages /Count {pages.Count} /Kids [{string.Join(' ', pageObjects.Select(n => $"{n} 0 R"))}] >>", compressible: true);
        if (padding > 0)
        {
            var junk = new byte[1 << 20];
            var padNumber = next++;
            var blocks = (int)Math.Max(1, padding >> 20);
            // written below as one object: the bytes are produced in the loop that writes the file
            padObject = (padNumber, blocks, junk);
        }
        if (userPassword != null) objects[encryptNumber] = Encoding.Latin1.GetBytes(EncryptDictionary());

        var info = "";
        var infoNumber = 0;
        if (title != null)
        {
            infoNumber = next++;
            objects[infoNumber] = Encoding.Latin1.GetBytes($"<< /Title {S(infoNumber, title)} >>");
            info = $" /Info {infoNumber} 0 R";
        }

        using var output = new MemoryStream();
        output.Write([.. "%PDF-1.7\n%"u8.ToArray(), 0xE2, 0xE3, 0xCF, 0xD3, (byte)10]);
        var offsets = new SortedDictionary<int, (int Type, long A, long B)>();
        long padOffset = -1;
        if (padObject is { } pad)
        {
            padOffset = output.Length;
            output.Write(Encoding.Latin1.GetBytes($"{pad.Number} 0 obj\n<< /Length {(long)pad.Blocks << 20} >>\nstream\n"));
            for (var i = 0; i < pad.Blocks; i++) output.Write(pad.Junk);
            output.Write("\nendstream\nendobj\n"u8);
        }
        var trailerExtra = $" /Root 1 0 R{info} /ID [{HexString(id)} {HexString(id)}]" + (userPassword != null ? $" /Encrypt {encryptNumber} 0 R" : "");

        if (modern && userPassword == null)
        {
            // one object stream with every dictionary, the content streams as ordinary objects, a cross-reference stream at the end
            var objStreamNumber = next++;
            var body = new StringBuilder();
            var header = new StringBuilder();
            foreach (var (number, text) in inObjectStream)
            {
                header.Append(number).Append(' ').Append(body.Length).Append(' ');
                body.Append(text).Append('\n');
            }
            var first = header.Length;
            var data = Deflate(Encoding.Latin1.GetBytes(header.ToString() + body));
            objects[objStreamNumber] = Concat(Encoding.Latin1.GetBytes($"<< /Type /ObjStm /N {inObjectStream.Count} /First {first} /Length {data.Length} /Filter /FlateDecode >>\nstream\n"),
                data, Encoding.Latin1.GetBytes("\nendstream"));
            for (var i = 0; i < inObjectStream.Count; i++) offsets[inObjectStream[i].Number] = (2, objStreamNumber, i);
            if (padObject is { } padded) offsets[padded.Number] = (1, padOffset, 0);
            foreach (var (number, bytes) in objects)
            {
                offsets[number] = (1, output.Length, 0);
                output.Write(Encoding.Latin1.GetBytes($"{number} 0 obj\n"));
                output.Write(bytes);
                output.Write("\nendobj\n"u8);
            }
            var xrefNumber = next++;
            var xrefOffset = output.Length;
            offsets[xrefNumber] = (1, xrefOffset, 0);
            var rows = new MemoryStream();
            for (var n = 0; n < xrefNumber + 1; n++)
            {
                var (type, a, b) = offsets.TryGetValue(n, out var e) ? e : (0, 0L, 0L);
                rows.WriteByte((byte)type);
                rows.Write([(byte)(a >> 24), (byte)(a >> 16), (byte)(a >> 8), (byte)a]);
                rows.Write([(byte)(b >> 8), (byte)b]);
            }
            var packed = Deflate(rows.ToArray());
            output.Write(Encoding.Latin1.GetBytes($"{xrefNumber} 0 obj\n<< /Type /XRef /Size {xrefNumber + 1} /W [1 4 2] /Length {packed.Length} /Filter /FlateDecode{trailerExtra} >>\nstream\n"));
            output.Write(packed);
            output.Write(Encoding.Latin1.GetBytes($"\nendstream\nendobj\nstartxref\n{xrefOffset}\n%%EOF\n"));
            return output.ToArray();
        }

        foreach (var (number, text) in inObjectStream) objects[number] = Encoding.Latin1.GetBytes(text);
        var table = new SortedDictionary<int, long>();
        if (padObject is { } padded2) table[padded2.Number] = padOffset;
        foreach (var (number, bytes) in objects)
        {
            table[number] = output.Length;
            output.Write(Encoding.Latin1.GetBytes($"{number} 0 obj\n"));
            output.Write(bytes);
            output.Write("\nendobj\n"u8);
        }
        var size = table.Keys.Max() + 1;
        var start = output.Length;
        var xref = new StringBuilder($"xref\n0 {size}\n");
        xref.Append("0000000000 65535 f \n");
        for (var n = 1; n < size; n++)
            xref.Append(table.TryGetValue(n, out var offset) ? $"{offset:D10} 00000 n \n" : "0000000000 65535 f \n");
        xref.Append($"trailer\n<< /Size {size}{trailerExtra} >>\nstartxref\n{start}\n%%EOF\n");
        output.Write(Encoding.Latin1.GetBytes(xref.ToString()));
        return output.ToArray();
    }

    // MARK: encryption (the standard security handler, R3 RC4-128 or R4 AES-128)

    private string? encryptText;

    private string EncryptDictionary()
    {
        if (encryptText != null) return encryptText;
        var owner = RandomNumberGenerator.GetBytes(32);
        const int permissions = -4;
        var revision = aes ? 4 : 3;
        // the file ID is written into the trailer by Build: the same bytes are needed here, so it is derived from a field
        var idBytes = FirstId;
        var input = new List<byte>(Padded(userPassword!));
        input.AddRange(owner);
        input.AddRange(BitConverter.GetBytes(permissions));
        input.AddRange(idBytes);
        var hash = MD5.HashData([.. input]);
        for (var i = 0; i < 50; i++) hash = MD5.HashData(hash.AsSpan(0, 16));
        fileKey = hash[..16];
        var check = MD5.HashData([.. PasswordPadding, .. idBytes]);
        var u = Rc4(fileKey, check);
        for (var i = 1; i <= 19; i++) u = Rc4(fileKey.Select(b => (byte)(b ^ i)).ToArray(), u);
        u = [.. u, .. new byte[16]];
        var filters = aes ? " /CF << /StdCF << /CFM /AESV2 /AuthEvent /DocOpen /Length 16 >> >> /StmF /StdCF /StrF /StdCF" : "";
        return encryptText = $"<< /Filter /Standard /V {(aes ? 4 : 2)} /R {revision} /Length 128 /P {permissions} /O {HexString(owner)} /U {HexString(u)}{filters} >>";
    }

    // the file ID has to be known before the encryption dictionary is made: it is fixed per fixture
    private byte[]? firstId;
    private byte[] FirstId => firstId ??= RandomNumberGenerator.GetBytes(16);

    private byte[] Encrypt(byte[] data, int number)
    {
        if (userPassword == null) return data;
        if (fileKey == null) EncryptDictionary(); // the key exists before the first object is written
        var input = new List<byte>(fileKey!) { (byte)number, (byte)(number >> 8), (byte)(number >> 16), 0, 0 };
        if (aes) input.AddRange("sAlT"u8.ToArray());
        var key = MD5.HashData([.. input])[..Math.Min(fileKey!.Length + 5, 16)];
        if (!aes) return Rc4(key, data);
        var iv = RandomNumberGenerator.GetBytes(16);
        using var cipher = Aes.Create();
        cipher.Key = key;
        return [.. iv, .. cipher.EncryptCbc(data, iv, PaddingMode.PKCS7)];
    }

    private static byte[] Padded(string password)
    {
        var bytes = Encoding.Latin1.GetBytes(password);
        var padded = new byte[32];
        var n = Math.Min(32, bytes.Length);
        Array.Copy(bytes, padded, n);
        Array.Copy(PasswordPadding, 0, padded, n, 32 - n);
        return padded;
    }

    private static byte[] Rc4(byte[] key, byte[] data)
    {
        var s = Enumerable.Range(0, 256).Select(i => (byte)i).ToArray();
        var j = 0;
        for (var i = 0; i < 256; i++)
        {
            j = (j + s[i] + key[i % key.Length]) & 255;
            (s[i], s[j]) = (s[j], s[i]);
        }
        var output = new byte[data.Length];
        int a = 0, b = 0;
        for (var n = 0; n < data.Length; n++)
        {
            a = (a + 1) & 255;
            b = (b + s[a]) & 255;
            (s[a], s[b]) = (s[b], s[a]);
            output[n] = (byte)(data[n] ^ s[(s[a] + s[b]) & 255]);
        }
        return output;
    }

    // MARK: pieces

    private static string HexString(byte[] bytes) => "<" + Convert.ToHexString(bytes) + ">";

    private static string Escape(string text) => text.Replace("\\", "\\\\").Replace("(", "\\(").Replace(")", "\\)");

    private static byte[] Deflate(byte[] data)
    {
        using var output = new MemoryStream();
        using (var z = new ZLibStream(output, CompressionLevel.Fastest, leaveOpen: true)) z.Write(data);
        return output.ToArray();
    }

    private static byte[] Concat(params byte[][] parts) => [.. parts.SelectMany(p => p)];
}
