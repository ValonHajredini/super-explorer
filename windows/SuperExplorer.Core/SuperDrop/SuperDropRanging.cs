namespace SuperExplorer.Core.SuperDrop;

/// <summary>A pair of computers, in no order (the smaller ID text first).</summary>
public readonly record struct SuperDropPairKey
{
    public string A { get; }
    public string B { get; }
    public SuperDropPairKey(string x, string y)
    {
        var small = string.CompareOrdinal(x, y) <= 0;
        A = small ? x : y;
        B = small ? y : x;
    }
}

/// <summary>NB13 (rule book §20.5): from the strength of a signal to a distance in metres. Pure; the constants are the rule book's.</summary>
public static class SuperDropRanging
{
    public const double P1m = -59.0;
    public const double Exponent = 2.3;
    public const double MinDistance = 0.1;
    public const double MaxDistance = 40.0;
    public const int MinRssi = -100;
    public const int MaxRssi = -20;
    public const int MedianWindow = 15;
    public const int MedianMinimum = 5;
    public const double KalmanP0 = 4.0;
    public const double KalmanQ = 0.02;
    public const double KalmanR = 1.0;
    public const int MinPairSamples = MedianMinimum;

    /// <summary>§20.5.1: null for a strength outside −100…−20 dBm (no sample).</summary>
    public static double? PathLoss(int rssi)
    {
        if (rssi < MinRssi || rssi > MaxRssi) return null;
        return Math.Min(MaxDistance, Math.Max(MinDistance, Math.Pow(10, (P1m - rssi) / (10 * Exponent))));
    }

    public static double Median(IReadOnlyList<double> values)
    {
        var s = values.OrderBy(x => x).ToArray();
        var n = s.Length;
        return n % 2 == 1 ? s[n / 2] : (s[n / 2 - 1] + s[n / 2]) / 2;
    }

    public readonly record struct Step(double? Distance, double? Median, double? Filtered);

    /// <summary>The filter of ONE direction of ONE pair: running median over the last 15 distances, then a 1-D Kalman filter over the medians.</summary>
    public sealed class PairFilter
    {
        private readonly List<double> _window = [];
        private double? _x;
        private double _p;
        public int Samples { get; private set; }

        public Step Add(int rssi)
        {
            if (PathLoss(rssi) is not { } d) return default;
            Samples++;
            _window.Add(d);
            if (_window.Count > MedianWindow) _window.RemoveAt(0);
            if (_window.Count < MedianMinimum) return new Step(d, null, null);
            var m = Median(_window);
            if (_x is { } current)
            {
                _p += KalmanQ;
                var k = _p / (_p + KalmanR);
                _x = current + k * (m - current);
                _p = (1 - k) * _p;
            }
            else
            {
                _x = m;
                _p = KalmanP0;
            }
            return new Step(d, m, _x);
        }

        /// <summary>The filtered distance, once the pair is <i>known</i> (§20.5.4).</summary>
        public double? Known => Samples >= MinPairSamples ? _x : null;
    }

    /// <summary>§20.5.4: both directions of a pair, weighted by their sample counts.</summary>
    public static Dictionary<SuperDropPairKey, double> Combine(IEnumerable<(string From, string To, double Distance, int Samples)> directed)
    {
        var sums = new Dictionary<SuperDropPairKey, (double Sum, int Count)>();
        foreach (var item in directed)
        {
            var key = new SuperDropPairKey(item.From, item.To);
            var old = sums.GetValueOrDefault(key);
            sums[key] = (old.Sum + item.Distance * item.Samples, old.Count + item.Samples);
        }
        return sums.ToDictionary(p => p.Key, p => p.Value.Sum / p.Value.Count);
    }
}

/// <summary>The filters of everything this computer hears, and the distances other computers told it (<c>near</c>). Pure.</summary>
public sealed class SuperDropRangeBook
{
    private readonly Dictionary<string, SuperDropRanging.PairFilter> _heard = new();
    private readonly Dictionary<SuperDropPairKey, Dictionary<string, (double Metres, int Samples)>> _told = new();

    public int SpeakersHeard => _heard.Count;
    /// <summary>The filter of every speaker heard (its distance, once enough samples came, and how many).</summary>
    public IReadOnlyDictionary<string, SuperDropRanging.PairFilter> Heard => _heard;

    public void Add(string speaker, int rssi)
    {
        if (!_heard.TryGetValue(speaker, out var f)) _heard[speaker] = f = new SuperDropRanging.PairFilter();
        f.Add(rssi);
    }

    /// <summary>§20.4.3: a <c>near</c> entry from <paramref name="from"/> about <paramref name="to"/> (replaces the one before from the same computer).</summary>
    public void Tell(string from, string to, double metres, int samples)
    {
        if (from == to) return;
        var key = new SuperDropPairKey(from, to);
        if (!_told.TryGetValue(key, out var byTeller)) _told[key] = byTeller = new();
        byTeller[from] = (metres, samples);
    }

    public void Forget(string speaker)
    {
        _heard.Remove(speaker);
        foreach (var key in _told.Keys.Where(k => k.A == speaker || k.B == speaker).ToList()) _told.Remove(key);
    }

    /// <summary>The distances between all pairs known now; <paramref name="me"/> is this computer's ID text.</summary>
    public Dictionary<SuperDropPairKey, double> Pairs(string me)
    {
        var directed = new List<(string From, string To, double Distance, int Samples)>();
        foreach (var (speaker, filter) in _heard) if (filter.Known is { } d) directed.Add((me, speaker, d, filter.Samples));
        foreach (var (key, byTeller) in _told)
            foreach (var (teller, value) in byTeller)
                directed.Add((teller, teller == key.A ? key.B : key.A, value.Metres, value.Samples));
        return SuperDropRanging.Combine(directed);
    }
}
