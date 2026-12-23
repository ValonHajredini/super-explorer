namespace SuperExplorer.Core.SuperDrop;

/// <summary>
/// The framing of a Super Drop line (rule book §9.1). After the TLS handshake the two computers speak in frames: a 4-byte big-endian length N of
/// everything after it (N at least 1), a type byte (1 control, 2 data) and N − 1 bytes of payload. A control payload is a UTF-8 JSON object of at most
/// 64 KiB; a data payload is an 8-byte big-endian offset and then 1 … 8 MiB of the file.
/// </summary>
public sealed class SuperDropFrame
{
    public const byte TypeControl = 1, TypeData = 2;
    public const int MaxControlBytes = 64 * 1024;
    public const int MaxPieceBytes = 8 * 1024 * 1024;
    /// <summary>What this app writes in one data frame (brief, decision 2); the reader still accepts up to <see cref="MaxPieceBytes"/>.</summary>
    public const int SendPieceBytes = 1024 * 1024;
    /// <summary>The longest value the length prefix may have: type byte + offset + a whole piece.</summary>
    public const int MaxLength = 1 + 8 + MaxPieceBytes;

    private SuperDropFrame(bool isControl, byte[] payload, ulong offset)
    {
        IsControl = isControl;
        Payload = payload;
        Offset = offset;
    }

    public bool IsControl { get; }
    public bool IsData => !IsControl;
    /// <summary>A control frame: the JSON text. A data frame: the bytes of the file's piece (without the offset).</summary>
    public byte[] Payload { get; }
    /// <summary>A data frame: where the piece starts within the file's stream.</summary>
    public ulong Offset { get; }

    public static SuperDropFrame Control(byte[] json) => new(true, json, 0);
    public static SuperDropFrame Data(ulong offset, byte[] bytes) => new(false, bytes, offset);

    /// <summary>The wire form. A payload over the limits cannot be written: that is a bug of the caller, so it throws.</summary>
    public byte[] Encode()
    {
        if (IsControl)
        {
            if (Payload.Length > MaxControlBytes) throw new InvalidOperationException("A control frame is at most 64 KiB.");
            var out1 = new byte[5 + Payload.Length];
            WriteLength(out1, Payload.Length + 1);
            out1[4] = TypeControl;
            Payload.CopyTo(out1, 5);
            return out1;
        }
        if (Payload.Length is 0 or > MaxPieceBytes) throw new InvalidOperationException("A data frame holds 1 byte to 8 MiB.");
        var data = new byte[13 + Payload.Length];
        WriteDataHeader(data, Offset, Payload.Length);
        Payload.CopyTo(data, 13);
        return data;
    }

    /// <summary>Several frames as one piece of bytes, in order (§15.7: a small file's frames go out in one write).</summary>
    public static byte[] EncodeBatch(IEnumerable<SuperDropFrame> frames)
    {
        using var stream = new MemoryStream();
        foreach (var frame in frames) stream.Write(frame.Encode());
        return stream.ToArray();
    }

    /// <summary>The 13 bytes in front of a data frame's bytes (length, type, offset) written into <paramref name="target"/>.</summary>
    public static void WriteDataHeader(Span<byte> target, ulong offset, int count)
    {
        WriteLength(target, count + 9);
        target[4] = TypeData;
        for (var i = 0; i < 8; i++) target[5 + i] = (byte)(offset >> (56 - 8 * i));
    }

    private static void WriteLength(Span<byte> target, int value)
    {
        target[0] = (byte)(value >> 24);
        target[1] = (byte)(value >> 16);
        target[2] = (byte)(value >> 8);
        target[3] = (byte)value;
    }
}

/// <summary>Why bytes are not a frame: the line is closed and nothing is answered (§9.1).</summary>
public enum SuperDropFrameError
{
    /// <summary>The length is 0, or bigger than its type allows.</summary>
    BadLength,
    UnknownType,
    /// <summary>A data frame with no offset or no bytes.</summary>
    BadData,
}

public enum SuperDropFrameStatus { NeedMore, Frame, Error }

public readonly record struct SuperDropFrameResult(SuperDropFrameStatus Status, SuperDropFrame? Frame, SuperDropFrameError? Error);

/// <summary>
/// Cuts a stream of bytes into frames. Feed it what the network gave, in any pieces; ask for frames until it answers <see cref="SuperDropFrameStatus.NeedMore"/>.
/// The length is judged the moment its four bytes are here and the type with the fifth: <b>nothing is allocated for a frame before its length passed the
/// limit</b>, and the reader never holds more than what was handed to it. After an error it stays finished: the line is to be closed.
/// </summary>
public sealed class SuperDropFrameReader
{
    private byte[] _buffer = new byte[256];
    private int _start, _end;
    private SuperDropFrameError? _failure;

    public int PendingBytes => _end - _start;
    public bool IsFailed => _failure is not null;

    public void Append(ReadOnlySpan<byte> data)
    {
        if (_failure is not null || data.IsEmpty) return;
        if (_buffer.Length - _end < data.Length)
        {
            var pending = _end - _start;
            if (_start > 0 && _buffer.Length - pending >= data.Length)
            {
                Buffer.BlockCopy(_buffer, _start, _buffer, 0, pending);
            }
            else
            {
                var bigger = new byte[Math.Max(_buffer.Length * 2, pending + data.Length)];
                Buffer.BlockCopy(_buffer, _start, bigger, 0, pending);
                _buffer = bigger;
            }
            _start = 0;
            _end = pending;
        }
        data.CopyTo(_buffer.AsSpan(_end));
        _end += data.Length;
    }

    public SuperDropFrameResult Next()
    {
        if (_failure is { } failed) return Fail(failed);
        var available = _end - _start;
        if (available < 4) return new(SuperDropFrameStatus.NeedMore, null, null);
        var length = (long)_buffer[_start] << 24 | (long)_buffer[_start + 1] << 16 | (long)_buffer[_start + 2] << 8 | _buffer[_start + 3];
        if (length < 1 || length > SuperDropFrame.MaxLength) return Fail(SuperDropFrameError.BadLength);
        if (available < 5) return new(SuperDropFrameStatus.NeedMore, null, null);
        var type = _buffer[_start + 4];
        switch (type)
        {
            case SuperDropFrame.TypeControl:
                if (length - 1 > SuperDropFrame.MaxControlBytes) return Fail(SuperDropFrameError.BadLength);
                break;
            case SuperDropFrame.TypeData:
                if (length < 10) return Fail(SuperDropFrameError.BadData);
                break;
            default:
                return Fail(SuperDropFrameError.UnknownType);
        }
        var total = 4 + (int)length;
        if (available < total) return new(SuperDropFrameStatus.NeedMore, null, null);
        SuperDropFrame frame;
        if (type == SuperDropFrame.TypeControl)
        {
            frame = SuperDropFrame.Control(_buffer.AsSpan(_start + 5, (int)length - 1).ToArray());
        }
        else
        {
            ulong offset = 0;
            for (var i = 0; i < 8; i++) offset = offset << 8 | _buffer[_start + 5 + i];
            frame = SuperDropFrame.Data(offset, _buffer.AsSpan(_start + 13, (int)length - 9).ToArray());
        }
        _start += total;
        if (_start == _end) _start = _end = 0;
        return new(SuperDropFrameStatus.Frame, frame, null);
    }

    private SuperDropFrameResult Fail(SuperDropFrameError error)
    {
        _failure = error;
        _buffer = new byte[16];
        _start = _end = 0;
        return new(SuperDropFrameStatus.Error, null, error);
    }
}
