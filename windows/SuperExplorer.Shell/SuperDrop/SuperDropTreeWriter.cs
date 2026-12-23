using System.Security.Cryptography;
using System.Text;
using SuperExplorer.Core;
using SuperExplorer.Core.SuperDrop;

namespace SuperExplorer.Shell.SuperDrop;

/// <summary>Why a tree could not be written. The sentence is in words; nothing of the transfer stays on disk.</summary>
public sealed class SuperDropWriteException(string reason, string? path = null) : Exception(reason)
{
    public string? Path { get; } = path;
}

/// <summary>What the receiver has to say about a file once it is whole: its hash, and whether Mac data could be kept (the volume may have no named streams).</summary>
public sealed record SuperDropFileDone(string Sha256, long Length, bool MacDataKept);

/// <summary>
/// Writes a received tree (§9.10, §10.2, §12.9, §13.5) into a hidden holder <c>.se-…</c> inside the destination folder and lands it in one step per top-level item.
/// Every component is made exclusively and never through a reparse point: a junction or symbolic link that appears in the holder is refused, never followed. Long paths work (the
/// <c>\\?\</c> form). A file is hashed as it is written; nothing shows under its final name before it is whole. A cancel or a failure removes the holder; a pause (Dispose) keeps it
/// for a resume (<see cref="Reopen"/>). Blocking calls: run them off the UI thread (the file sink is async).
/// </summary>
public sealed class SuperDropTreeWriter : IDisposable
{
    public const string HolderPrefix = ".se-";
    private static readonly byte[] ZoneBytes = Encoding.ASCII.GetBytes("[ZoneTransfer]\r\nZoneId=3\r\n");

    private readonly string _destination;
    private readonly SuperDropStagingLedger? _ledger;
    private readonly List<(string Path, SuperDropPlannedEntry Planned)> _folders = [];
    private bool _finished;
    private readonly List<SuperDropFileSink> _open = [];

    private SuperDropTreeWriter(string destination, string holder, SuperDropStagingLedger? ledger, bool streamsSupported)
    {
        _destination = destination;
        Holder = holder;
        _ledger = ledger;
        StreamsSupported = streamsSupported;
    }

    /// <summary>The hidden working folder (full path).</summary>
    public string Holder { get; }

    /// <summary>False when the volume has no named streams: files still land, Mac data cannot be kept and <see cref="MacDataDropped"/> says so.</summary>
    public bool StreamsSupported { get; }

    /// <summary>At least one file carried Mac data that this volume could not keep. One sentence on the card: <see cref="MacDataSentence"/>.</summary>
    public bool MacDataDropped { get; private set; }

    public string MacDataSentence => "Some Mac-only data (such as extended attributes) could not be kept on this disk, which does not support it. The files themselves arrived.";

    /// <summary>Is this the name of a working folder? A list of the app's own must leave it out.</summary>
    public static bool IsHolderName(string name) => name.StartsWith(HolderPrefix, StringComparison.Ordinal);

    /// <summary>Makes the holder, after writing it into the ledger. The destination must exist.</summary>
    public static SuperDropTreeWriter Begin(string destination, SuperDropStagingLedger? ledger = null, string? tag = null)
    {
        destination = PathUtil.Normalize(destination);
        if (!Directory.Exists(PathUtil.Extended(destination))) throw new SuperDropWriteException("The destination folder is not there.", destination);
        var facts = SuperDropVolume.Read(destination);
        for (var attempt = 0; attempt < 20; attempt++)
        {
            var name = HolderPrefix + (tag is null ? "" : tag + "-") + Guid.NewGuid().ToString("N")[..12];
            var holder = PathUtil.Combine(destination, name);
            ledger?.Register(holder); // written before the folder exists: a crash in between leaves nothing unknown
            try
            {
                Directory.CreateDirectory(PathUtil.Extended(holder));
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException)
            {
                ledger?.Release(holder);
                if (attempt == 19) throw new SuperDropWriteException("A working folder could not be made in the destination: " + e.Message, destination);
                continue;
            }
            try { File.SetAttributes(PathUtil.Extended(holder), FileAttributes.Directory | FileAttributes.Hidden); } catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
            return new SuperDropTreeWriter(destination, holder, ledger, facts.SupportsNamedStreams != false);
        }
        throw new SuperDropWriteException("A working folder could not be made.", destination);
    }

    /// <summary>Takes up a paused transfer's holder again (§13.5). The holder must be one of ours, a real folder (never a link) directly inside <paramref name="destination"/>.</summary>
    public static SuperDropTreeWriter Reopen(string destination, string holder, SuperDropStagingLedger? ledger = null)
    {
        destination = PathUtil.Normalize(destination);
        holder = PathUtil.Normalize(holder);
        var name = Path.GetFileName(holder);
        if (!IsHolderName(name) || !PathUtil.Comparer.Equals(PathUtil.Normalize(Path.GetDirectoryName(holder)!), destination))
            throw new SuperDropWriteException("That is not a working folder of this destination.", holder);
        var attributes = File.GetAttributes(PathUtil.Extended(holder));
        if (!attributes.HasFlag(FileAttributes.Directory) || attributes.HasFlag(FileAttributes.ReparsePoint))
            throw new SuperDropWriteException("The working folder is not a plain folder any more.", holder);
        ledger?.Register(holder);
        return new SuperDropTreeWriter(destination, holder, ledger, SuperDropVolume.Read(destination).SupportsNamedStreams != false);
    }

    private string DiskPath(SuperDropPlannedEntry planned)
    {
        var parts = planned.WrittenPath.Split('/');
        var path = Holder;
        foreach (var part in parts) path = PathUtil.Combine(path, part);
        return path;
    }

    /// <summary>
    /// Refuses a path that runs through a link: every component below the holder that exists must be a plain folder (no reparse point of any kind). A parent that is not there is refused too
    /// (the list names a folder before what is in it).
    /// </summary>
    private void RequirePlainParents(SuperDropPlannedEntry planned)
    {
        var parts = planned.WrittenPath.Split('/');
        var path = Holder;
        CheckPlainFolder(path);
        for (var i = 0; i < parts.Length - 1; i++)
        {
            path = PathUtil.Combine(path, parts[i]);
            CheckPlainFolder(path);
        }
    }

    internal void RequirePlainParentsOf(SuperDropPlannedEntry planned) => RequirePlainParents(planned);

    private readonly List<string> _unsynced = [];

    internal void NoteFinished(string path) { lock (_unsynced) _unsynced.Add(path); }

    /// <summary>
    /// "Everything finished up to here is now safe on disk" (§13.5). Files are no longer flushed one by one as they finish (an fsync cost 3 ms a file here: 33 s for 10,000 small files, 8 s for one 1 GiB file);
    /// they are remembered, and this flushes every file finished since the last call, in parallel. The resume record must call it BEFORE it writes a line that says a file is whole (at most once a second); the file
    /// that is still arriving is made durable by <see cref="SuperDropFileSink.Flush"/>. Without resume nobody needs it: a transfer that ends any other way leaves nothing.
    /// </summary>
    public void MakeFinishedDurable()
    {
        string[] paths;
        lock (_unsynced) { paths = [.. _unsynced]; _unsynced.Clear(); }
        if (paths.Length == 0) return;
        Parallel.ForEach(paths, new ParallelOptions { MaxDegreeOfParallelism = Math.Min(4, Environment.ProcessorCount) }, path =>
        {
            var extended = PathUtil.Extended(path);
            FileAttributes? restore = null;
            try
            {
                try { FlushPath(extended); }
                catch (UnauthorizedAccessException)
                {
                    // a locked (read-only) file cannot be opened for writing: lift the flag for the flush and put it back
                    var attributes = File.GetAttributes(extended);
                    if (!attributes.HasFlag(FileAttributes.ReadOnly)) throw;
                    restore = attributes;
                    File.SetAttributes(extended, attributes & ~FileAttributes.ReadOnly);
                    FlushPath(extended);
                }
            }
            finally { if (restore is { } was) File.SetAttributes(extended, was); }
        });
    }

    private static void FlushPath(string extended)
    {
        using var handle = File.OpenHandle(extended, FileMode.Open, FileAccess.Write, FileShare.ReadWrite | FileShare.Delete);
        RandomAccess.FlushToDisk(handle);
    }

    private static void CheckPlainFolder(string path)
    {
        FileAttributes attributes;
        try { attributes = File.GetAttributes(PathUtil.Extended(path)); }
        catch (Exception e) when (e is FileNotFoundException or DirectoryNotFoundException) { throw new SuperDropWriteException("A folder of the transfer is missing.", path); }
        if (attributes.HasFlag(FileAttributes.ReparsePoint)) throw new SuperDropWriteException("A link was found where a folder should be, so nothing was written through it.", path);
        if (!attributes.HasFlag(FileAttributes.Directory)) throw new SuperDropWriteException("A file was found where a folder should be.", path);
    }

    /// <summary>Makes the folder entry. Exclusive: a name that is taken is refused.</summary>
    public void CreateFolder(SuperDropPlannedEntry planned)
    {
        RequirePlainParents(planned);
        var path = DiskPath(planned);
        var extended = PathUtil.Extended(path);
        if (Directory.Exists(extended) || File.Exists(extended))
        {
            // a folder this writer made before a pause is fine (resume); anything else, and any link, is refused
            CheckPlainFolder(path);
            if (!_folders.Any(f => f.Planned.Index == planned.Index)) _folders.Add((path, planned));
            return;
        }
        try { Directory.CreateDirectory(extended); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { throw new SuperDropWriteException("A folder could not be made: " + e.Message, path); }
        CheckPlainFolder(path);
        _folders.Add((path, planned));
    }

    /// <summary>
    /// Opens the file entry for writing. <paramref name="at"/> is where to continue: 0 makes the file (exclusive), more reopens the partial file, cuts it to that length and takes up its hash
    /// (a file shorter than that is refused).
    /// </summary>
    public SuperDropFileSink OpenFile(SuperDropPlannedEntry planned, long at = 0, bool buffered = false)
    {
        if (planned.Entry.Kind == SuperDropEntryKind.Folder) throw new SuperDropWriteException("A folder is not a file.");
        if (!buffered) RequirePlainParents(planned); // a buffered file makes this check, and the file itself, when its worker finishes it
        var path = DiskPath(planned);
        var sink = new SuperDropFileSink(this, planned, path, at, buffered);
        lock (_open) _open.Add(sink);
        return sink;
    }

    /// <summary>A link arrives as a small file (0 bytes) with the stream carrying the target (§12.9). The stream is only for the sender to read back; it is never applied.</summary>
    public SuperDropFileDone WriteLink(SuperDropPlannedEntry planned)
    {
        using var sink = OpenFile(planned);
        return sink.Complete();
    }

    /// <summary>Sets the dates and flags of every folder, in reverse order of making, so writing a child never changes its parent's date. Call it once, before <see cref="Land"/>.</summary>
    public void FinishFolders()
    {
        for (var i = _folders.Count - 1; i >= 0; i--)
        {
            var (path, planned) = _folders[i];
            var extended = PathUtil.Extended(path);
            if (planned.Entry.Mac is { } mac && SuperDropMacRules.NeedsStream(mac, null)) WriteMacStream(path, planned, mac, null, null);
            try
            {
                if (planned.Entry.Mac?.Modified is { } modified) Directory.SetLastWriteTimeUtc(extended, FromMs(modified));
                if (planned.Entry.Mac?.Created is { } created) Directory.SetCreationTimeUtc(extended, FromMs(created));
                if (((planned.Entry.Mac?.Flags ?? 0) & SuperDropMacData.Hidden) != 0)
                    File.SetAttributes(extended, File.GetAttributes(extended) | FileAttributes.Hidden);
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException or ArgumentOutOfRangeException) { }
        }
    }

    private static DateTime FromMs(long ms) => DateTime.UnixEpoch.AddMilliseconds(Math.Clamp(ms, -62135596800000L + 86400000L, 253402300799000L - 86400000L));

    internal bool WriteMacStream(string path, SuperDropPlannedEntry planned, SuperDropMacData mac, string? link, IReadOnlyList<byte[]>? bigValues)
    {
        var values = new Dictionary<string, byte[]>(StringComparer.Ordinal);
        foreach (var (name, value) in mac.Small) values[name] = value;
        if (bigValues is not null)
            for (var i = 0; i < mac.Big.Count && i < bigValues.Count; i++) values[mac.Big[i].Name] = bigValues[i];
        var document = new SuperDropMacStream(new SuperDropMacData { Mode = mac.Mode, TrueName = mac.TrueName }, values, link);
        if (!StreamsSupported) { MacDataDropped = true; return false; }
        if (SuperDropStreams.Write(path, SuperDropStreams.Mac, document.Encode())) return true;
        MacDataDropped = true;
        return false;
    }

    internal static bool WriteZone(string path) => SuperDropStreams.Write(path, SuperDropStreams.Zone, ZoneBytes);

    /// <summary>
    /// Moves each top-level item of <paramref name="planned"/> out of the holder into the destination, each under the first free name ("name 2.ext", exclusive: the system refuses a taken name), then removes the holder.
    /// Returns the final path of each top-level item by its written name. If one fails the ones that landed are taken away again and the holder is removed: the person gets all or nothing.
    /// </summary>
    public IReadOnlyDictionary<string, string> Land(IEnumerable<SuperDropPlannedEntry> planned)
    {
        if (_finished) throw new InvalidOperationException("Already landed.");
        var tops = planned.Where(p => !p.WrittenPath.Contains('/')).ToList();
        var landed = new List<string>();
        var result = new Dictionary<string, string>(StringComparer.Ordinal);
        try
        {
            foreach (var top in tops)
            {
                var from = PathUtil.Combine(Holder, top.WrittenPath);
                var isFolder = top.Entry.Kind == SuperDropEntryKind.Folder;
                for (var n = 1; ; n++)
                {
                    var name = n == 1 ? top.WrittenPath : SuperDropNameRules.Windows.Numbered(top.WrittenPath, n, isFolder);
                    var to = PathUtil.Combine(_destination, name);
                    try
                    {
                        if (isFolder) Directory.Move(PathUtil.Extended(from), PathUtil.Extended(to)); // refuses an existing name
                        else File.Move(PathUtil.Extended(from), PathUtil.Extended(to), overwrite: false);
                    }
                    catch (IOException) when (Exists(to)) { if (n > 10_000) throw new SuperDropWriteException("No free name was found.", to); continue; }
                    landed.Add(to);
                    result[top.WrittenPath] = to;
                    break;
                }
            }
        }
        catch
        {
            foreach (var path in landed) { try { SuperDropDelete.Tree(path); } catch (Exception e) when (e is IOException or UnauthorizedAccessException) { } }
            Abort();
            throw;
        }
        _finished = true;
        try { SuperDropDelete.Tree(Holder); } catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
        _ledger?.Release(Holder);
        return result;
    }

    private static bool Exists(string path) => File.Exists(PathUtil.Extended(path)) || Directory.Exists(PathUtil.Extended(path));

    /// <summary>The transfer ended without landing (cancel, failure, a refusal): everything that was written is removed, the holder included.</summary>
    public void Abort()
    {
        _finished = true;
        lock (_open) { foreach (var sink in _open) sink.Dispose(); _open.Clear(); } // a file still open would keep its folder from going
        try { if (Directory.Exists(PathUtil.Extended(Holder))) SuperDropDelete.Tree(Holder); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return; } // stays in the ledger: the next start tries again
        _ledger?.Release(Holder);
    }

    /// <summary>A pause: nothing is removed (the holder stays for a resume, and in the ledger).</summary>
    public void Dispose() { }
}

/// <summary>One file being written: bytes in, hash out. The file's own bytes go to the file; what follows them (the big attributes, §12.4) is kept for the Mac-data stream.</summary>
public sealed class SuperDropFileSink : IDisposable
{
    private readonly SuperDropTreeWriter _writer;
    private readonly SuperDropPlannedEntry _planned;
    private readonly string _path;
    private readonly FileStream? _file;
    private readonly Microsoft.Win32.SafeHandles.SafeFileHandle? _handle;
    /// <summary>The hash of the piece before: SHA-256 (the slowest step, and one stream cannot be split) runs beside the disk write of the same piece, one piece at a time.</summary>
    private Task _hashing = Task.CompletedTask;
    private byte[]? _data;
    private readonly IncrementalHash _hash = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
    private readonly MemoryStream _big = new();
    private readonly long _ownLength;
    private long _total;
    private bool _completed;

    /// <summary>The most a file may hold to be kept in memory and finished by a worker (see <see cref="SuperDropFileFinisher"/>); bigger ones stream to disk as they arrive.</summary>
    public const long BufferedLimit = 256 * 1024;

    /// <summary>True when the bytes are kept in memory until <see cref="CompleteBuffered"/>: no handle is open while the file arrives.</summary>
    public bool IsBuffered => _data is not null;
    /// <summary>Where a worker says why a file could not be finished (the session sets it).</summary>
    public Action<string>? Log { get; set; }

    internal SuperDropFileSink(SuperDropTreeWriter writer, SuperDropPlannedEntry planned, string path, long at, bool buffered = false)
    {
        _writer = writer;
        _planned = planned;
        _path = path;
        _ownLength = planned.Entry.Kind == SuperDropEntryKind.File ? planned.Entry.Size : 0;
        var extended = PathUtil.Extended(path);
        if (buffered && at == 0 && planned.Entry.StreamSize <= BufferedLimit)
        {
            _data = System.Buffers.ArrayPool<byte>.Shared.Rent((int)Math.Max(_ownLength, 1));
            return;
        }
        try
        {
            if (at == 0)
            {
                _file = new FileStream(extended, new FileStreamOptions { Mode = FileMode.CreateNew, Access = FileAccess.ReadWrite, Share = FileShare.Read, BufferSize = 1, Options = FileOptions.Asynchronous });
                _handle = _file.SafeFileHandle;
            }
            else
            {
                // the partial file must be ours and plain: never a link, never longer than it should be
                if (File.GetAttributes(extended).HasFlag(FileAttributes.ReparsePoint)) throw new SuperDropWriteException("A link was found where a file should be.", path);
                _file = new FileStream(extended, new FileStreamOptions { Mode = FileMode.Open, Access = FileAccess.ReadWrite, Share = FileShare.Read, BufferSize = 1, Options = FileOptions.Asynchronous });
                _handle = _file.SafeFileHandle;
                var onDisk = Math.Min(at, _ownLength);
                if (_file.Length < onDisk) throw new SuperDropWriteException("The part of the file that arrived is shorter than it was said to be.", path);
                _file.SetLength(onDisk);
                var buffer = new byte[1 << 16];
                _file.Position = 0;
                long left = onDisk;
                while (left > 0)
                {
                    var read = _file.Read(buffer, 0, (int)Math.Min(buffer.Length, left));
                    if (read == 0) throw new SuperDropWriteException("The part of the file that arrived could not be read.", path);
                    _hash.AppendData(buffer, 0, read);
                    left -= read;
                }
                _total = onDisk;
                // what came after the file's own bytes (a big attribute) is not kept across a pause: a resume point never lies inside one
                if (at > _ownLength) throw new SuperDropWriteException("A resume point inside the Mac data is not supported.", path);
            }
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            throw new SuperDropWriteException(e is IOException && File.Exists(extended) && at == 0 ? "A file of that name is already there." : "A file could not be made: " + e.Message, path);
        }
    }

    public long Written => _total;

    public async ValueTask WriteAsync(ReadOnlyMemory<byte> bytes, CancellationToken cancel = default)
    {
        if (_completed) throw new InvalidOperationException("The file is complete.");
        // a buffered file is hashed by the worker that finishes it; any other is hashed here, beside the disk write (the piece stays alive in `bytes`)
        if (_data is null) { await _hashing.ConfigureAwait(false); _hashing = Task.Run(() => _hash.AppendData(bytes.Span)); }
        var own = (int)Math.Min(bytes.Length, Math.Max(_ownLength - _total, 0));
        if (own > 0)
        {
            if (_data is not null) bytes.Span[..own].CopyTo(_data.AsSpan((int)_total));
            else await _file!.WriteAsync(bytes[..own], cancel).ConfigureAwait(false);
        }
        if (own < bytes.Length)
        {
            if (_big.Length + (bytes.Length - own) > SuperDropMacRules.MaxBigPerEntry) throw new SuperDropWriteException("The file's Mac data is larger than allowed.", _path);
            _big.Write(bytes.Span[own..]);
        }
        _total += bytes.Length;
    }

    /// <summary>Forces what was written to the disk (§13.5: a resume record never claims bytes that are not there).</summary>
    public void Flush() => _file?.Flush(true);

    /// <summary>Called with the offset a background flush is about to make durable and after it did (a test slows the flush and watches what the record says).</summary>
    internal static Action<long>? FlushStarted, FlushDone;

    /// <summary>
    /// Makes what had been written up to <paramref name="upTo"/> (an offset noted on the session loop) durable, from ANOTHER thread, while the loop goes on receiving: it flushes the file's own handle, so
    /// nothing is closed or shared. The file has no buffer of its own (BufferSize 1), so every byte the loop counted as written is already in the system's cache when this runs.
    /// </summary>
    public void FlushWritten(long upTo)
    {
        lock (_flushGate) // Dispose waits for a flush that is under way: a file still open on another thread would refuse the resume that reopens it
        {
            if (_disposed) return;
            FlushStarted?.Invoke(upTo);
            if (_handle is { IsClosed: false } handle) RandomAccess.FlushToDisk(handle);
            FlushDone?.Invoke(upTo);
        }
    }

    private readonly object _flushGate = new();
    private bool _disposed;

    /// <summary>The file is whole: its hash, Mac data kept in the stream, the Mark of the Web, then its dates and flags — last, so nothing changes them again.</summary>
    public SuperDropFileDone Complete()
    {
        if (_completed) throw new InvalidOperationException("Already complete.");
        var expected = _planned.Entry.Kind == SuperDropEntryKind.File ? _planned.Entry.StreamSize : 0;
        if (_total != expected) throw new SuperDropWriteException($"The file has {_total} bytes where {expected} were said.", _path);
        _completed = true;
        // No fsync here: a finished file is made durable by SuperDropTreeWriter.MakeFinishedDurable, just before a resume record says so (§13.5).
        _file!.Dispose();
        _hashing.GetAwaiter().GetResult();
        var hash = Convert.ToHexString(_hash.GetHashAndReset()).ToLowerInvariant();
        var entry = _planned.Entry;
        var kept = true;
        var mac = entry.Mac;
        var link = entry.Kind == SuperDropEntryKind.Link ? entry.LinkTarget : null;
        if (link is not null || SuperDropMacRules.NeedsStream(mac, null))
        {
            var big = mac is { Big.Count: > 0 } ? SplitBig(mac) : null;
            kept = _writer.WriteMacStream(_path, _planned, mac ?? new SuperDropMacData(), link, big);
        }
        SuperDropTreeWriter.WriteZone(_path); // best effort: a volume without streams cannot hold it
        Finish(mac);
        _writer.NoteFinished(_path);
        return new SuperDropFileDone(hash, _total, kept);
    }

    /// <summary>
    /// A buffered file is whole: check its hash against <paramref name="expectedSha256"/> and, only when it matches, write it (one handle: create, write, close), keep its Mac data, put the Mark of the Web and
    /// set its dates. Runs on a worker thread. Returns false (and writes nothing) when the hash differs.
    /// </summary>
    public bool CompleteBuffered(string expectedSha256)
    {
        if (_completed) throw new InvalidOperationException("Already complete.");
        var expected = _planned.Entry.Kind == SuperDropEntryKind.File ? _planned.Entry.StreamSize : 0;
        if (_total != expected) throw new SuperDropWriteException($"The file has {_total} bytes where {expected} were said.", _path);
        _completed = true;
        var own = (int)_ownLength;
        using (var hash = IncrementalHash.CreateHash(HashAlgorithmName.SHA256))
        {
            hash.AppendData(_data.AsSpan(0, own));
            if (_big.Length > 0) hash.AppendData(_big.GetBuffer().AsSpan(0, (int)_big.Length));
            if (!string.Equals(Convert.ToHexString(hash.GetHashAndReset()), expectedSha256, StringComparison.OrdinalIgnoreCase)) return false;
        }
        RequirePlain();
        var extended = PathUtil.Extended(_path);
        try
        {
            using var file = new FileStream(extended, new FileStreamOptions { Mode = FileMode.CreateNew, Access = FileAccess.Write, Share = FileShare.Read, BufferSize = 1 });
            // Mac data and the Mark of the Web are other streams of the file. They are written FIRST, while the file is still empty (a scanner that looks at the file when a stream appears then has nothing to read:
            // with 100 KiB files the stream cost 11 ms each when written after the data, 0.6 ms before), and the dates are set LAST on this same handle (writing a stream changes the date), so no second open is needed.
            var entry = _planned.Entry;
            var mac = entry.Mac;
            var link = entry.Kind == SuperDropEntryKind.Link ? entry.LinkTarget : null;
            if (link is not null || SuperDropMacRules.NeedsStream(mac, null))
            {
                var big = mac is { Big.Count: > 0 } ? SplitBig(mac) : null;
                _writer.WriteMacStream(_path, _planned, mac ?? new SuperDropMacData(), link, big);
            }
            SuperDropTreeWriter.WriteZone(_path);
            file.Write(_data, 0, own);
            SetDates(file.SafeFileHandle, mac);
            FinishFlags(mac);
            _writer.NoteFinished(_path);
            return true;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            throw new SuperDropWriteException(e is IOException && File.Exists(extended) ? "A file of that name is already there." : "A file could not be made: " + e.Message, _path);
        }
    }

    private void RequirePlain() => _writer.RequirePlainParentsOf(_planned);

    private List<byte[]> SplitBig(SuperDropMacData mac)
    {
        var all = _big.ToArray();
        var values = new List<byte[]>();
        long at = 0;
        foreach (var b in mac.Big)
        {
            if (at + b.Size > all.Length) throw new SuperDropWriteException("The file's Mac data is shorter than it was said to be.", _path);
            values.Add(all.AsSpan((int)at, (int)b.Size).ToArray());
            at += b.Size;
        }
        return values;
    }

    private void Finish(SuperDropMacData? mac)
    {
        var extended = PathUtil.Extended(_path);
        try
        {
            if (mac?.Modified is not null || mac?.Created is not null)
            {
                // one open for both dates (three opens cost 1.5 ms a file on this kind of disk)
                using var handle = File.OpenHandle(extended, FileMode.Open, FileAccess.Write, FileShare.ReadWrite | FileShare.Delete);
                SetDates(handle, mac);
            }
            FinishFlags(mac);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or ArgumentOutOfRangeException) { }
    }

    private static void SetDates(Microsoft.Win32.SafeHandles.SafeFileHandle handle, SuperDropMacData? mac)
    {
        if (mac?.Modified is { } modified) File.SetLastWriteTimeUtc(handle, DateTime.UnixEpoch.AddMilliseconds(Math.Clamp(modified, -62135596800000L + 86400000L, 253402300799000L - 86400000L)));
        if (mac?.Created is { } created) File.SetCreationTimeUtc(handle, DateTime.UnixEpoch.AddMilliseconds(Math.Clamp(created, -62135596800000L + 86400000L, 253402300799000L - 86400000L)));
    }

    private void FinishFlags(SuperDropMacData? mac)
    {
        var extended = PathUtil.Extended(_path);
        try
        {
            var flags = mac?.Flags ?? 0;
            if ((flags & (SuperDropMacData.Hidden | SuperDropMacData.Locked)) != 0)
            {
                var attributes = File.GetAttributes(extended);
                if ((flags & SuperDropMacData.Hidden) != 0) attributes |= FileAttributes.Hidden;
                if ((flags & SuperDropMacData.Locked) != 0) attributes |= FileAttributes.ReadOnly;
                File.SetAttributes(extended, attributes);
            }
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or ArgumentOutOfRangeException) { }
    }

    public void Dispose()
    {
        try { _hashing.GetAwaiter().GetResult(); } catch (Exception) { }
        lock (_flushGate) { _disposed = true; _file?.Dispose(); }
        if (_data is not null) { System.Buffers.ArrayPool<byte>.Shared.Return(_data); _data = null; }
        _hash.Dispose();
        _big.Dispose();
    }
}
