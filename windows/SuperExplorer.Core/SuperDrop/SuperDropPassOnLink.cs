namespace SuperExplorer.Core.SuperDrop;

// NB16 (rule book §23.6): one Bluetooth link can carry either the share channel (§21) or ONE passed-on envelope. The first frame says which. This is the whole
// decision, pure, so the app's and the helper's incoming-link code cannot disagree.

public static class SuperDropPassOnLink
{
    /// <summary>The first frame's type of a passed-on envelope (the share channel uses 1, 2 and 3).</summary>
    public const byte FrameType = 0x10;
    /// <summary>The first frame's type of a "who is near" message.</summary>
    public const byte NearFrameType = 0x11;
    /// <summary>A link that has said nothing for this long is cut (the share's handshake timer, the same 10 s).</summary>
    public const double IdleSeconds = 10.0;

    public static byte[] Encode(ReadOnlySpan<byte> envelope) => SuperDropShareFrame.Encode(FrameType, envelope);
    public static byte[] EncodeWhoIsNear(ReadOnlySpan<byte> message) => SuperDropShareFrame.Encode(NearFrameType, message);

    public enum AdmissionKind { Take, Refuse, EvictSilentAndTake }

    /// <summary>
    /// What to do with a NEW incoming link while one that has not shown its first frame yet may hold the channel. One such link is held at a time, but a silent one can never
    /// keep a real computer out for ever: the holder is evicted by the next arrival once it has been silent for half the cut-off (5 s of the 10).
    /// </summary>
    public static class Admission
    {
        public static AdmissionKind Decide(double? silentHolderAge, double idleSeconds = IdleSeconds)
        {
            if (silentHolderAge is not { } age) return AdmissionKind.Take;
            return age >= idleSeconds / 2 ? AdmissionKind.EvictSilentAndTake : AdmissionKind.Refuse;
        }
    }

    public abstract record Verdict
    {
        /// <summary>Fewer than five bytes so far.</summary>
        public sealed record NeedMore : Verdict;
        /// <summary>Not ours: hand every byte read so far to the share channel's reader, exactly as if it had been first.</summary>
        public sealed record ShareChannel(byte[] Replay) : Verdict;
        public sealed record Envelope(byte[] Bytes) : Verdict;
        public sealed record WhoIsNear(byte[] Bytes) : Verdict;
        /// <summary>Still reading the frame.</summary>
        public sealed record Reading : Verdict;
        /// <summary>The first frame is unknown, too large or too small, or something follows it: the link is closed. Nothing is passed on and nothing is stored.</summary>
        public sealed record Close(string Why) : Verdict;
    }

    /// <summary>Reads the start of an incoming link. Feed it bytes as they come; once it has said anything but NeedMore / Reading the answer is final.</summary>
    public sealed class Dispatcher
    {
        private readonly List<byte> _buffer = [];
        private bool _decided;

        public Verdict Append(ReadOnlySpan<byte> bytes)
        {
            if (_decided) return new Verdict.Close("after the end");
            _buffer.AddRange(bytes.ToArray());
            if (_buffer.Count < 5) return new Verdict.NeedMore();
            var length = (long)((uint)_buffer[0] << 24 | (uint)_buffer[1] << 16 | (uint)_buffer[2] << 8 | _buffer[3]);
            var type = _buffer[4];
            switch (type)
            {
                case SuperDropShareFrame.TypeInit or SuperDropShareFrame.TypeResponse or SuperDropShareFrame.TypeSealed:
                    _decided = true;
                    return new Verdict.ShareChannel(_buffer.ToArray());
                case FrameType or NearFrameType:
                {
                    var body = length - 1;
                    var min = type == FrameType ? SuperDropPassOn.HeaderBytes : SuperDropWhoIsNear.HeaderBytes;
                    var max = type == FrameType ? SuperDropPassOn.MaxEnvelopeBytes : SuperDropWhoIsNear.HeaderBytes + SuperDropWhoIsNear.MaxEntries * SuperDropWhoIsNear.EntryBytes;
                    if (length < 1 || body < min || body > max) { _decided = true; return new Verdict.Close("size"); }
                    if (_buffer.Count < 4 + length) return new Verdict.Reading();
                    _decided = true;
                    if (_buffer.Count != 4 + length) return new Verdict.Close("bytes after the frame");
                    var bytesOut = _buffer.GetRange(5, (int)body).ToArray();
                    return type == FrameType ? new Verdict.Envelope(bytesOut) : new Verdict.WhoIsNear(bytesOut);
                }
                default:
                    _decided = true;
                    return new Verdict.Close("unknown first frame");
            }
        }
    }
}
