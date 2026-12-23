namespace SuperExplorer.Core.SuperDrop;

/// <summary>A point on the map in metres, y growing down (rule book §20.6).</summary>
public readonly record struct SuperDropMetrePoint(double X, double Y)
{
    public double Length => Math.Sqrt(X * X + Y * Y);
    public double DistanceTo(SuperDropMetrePoint other) => Math.Sqrt((X - other.X) * (X - other.X) + (Y - other.Y) * (Y - other.Y));
}

/// <summary>Two points of a layout (by index; the smaller first).</summary>
public readonly record struct SuperDropIndexPair
{
    public int I { get; }
    public int J { get; }
    public SuperDropIndexPair(int a, int b) { I = Math.Min(a, b); J = Math.Max(a, b); }
}

/// <summary>NB13 (rule book §20.6–§20.8): from distances to a map. Pure and deterministic, on IEEE doubles; the constants are the rule book's and <c>signal.json</c> pins them.</summary>
public static class SuperDropLayout
{
    public const int Iterations = 100;
    public const double WeightFloor = 1.0;
    public const double GoldenAngle = 2.399963229728653;
    public const double MoveThreshold = 0.6;
    public const double MoveRelative = 0.2;
    public const double RingBase = 0.5;
    public const double RingPerMetre = 0.25;
    public const double RingMax = 3.0;

    /// <summary>Gauss–Jordan with partial pivoting; null for a singular matrix.</summary>
    private static double[][]? Invert(double[][] a)
    {
        var n = a.Length;
        var m = new double[n][];
        for (var i = 0; i < n; i++)
        {
            m[i] = new double[2 * n];
            Array.Copy(a[i], m[i], n);
            m[i][n + i] = 1.0;
        }
        for (var c = 0; c < n; c++)
        {
            var p = c;
            for (var r = c; r < n; r++) if (Math.Abs(m[r][c]) > Math.Abs(m[p][c])) p = r;
            (m[c], m[p]) = (m[p], m[c]);
            var pivot = m[c][c];
            if (Math.Abs(pivot) <= 1e-12) return null;
            for (var k = 0; k < 2 * n; k++) m[c][k] /= pivot;
            for (var r = 0; r < n; r++)
            {
                if (r == c || m[r][c] == 0) continue;
                var f = m[r][c];
                for (var k = 0; k < 2 * n; k++) m[r][k] -= f * m[c][k];
            }
        }
        return m.Select(row => row[n..]).ToArray();
    }

    /// <summary>§20.6: weighted SMACOF, point 0 (me) fixed at the origin, 100 iterations from the golden-angle start. Null when the pairs do not join every point to me.</summary>
    public static SuperDropMetrePoint[]? Smacof(int count, IReadOnlyDictionary<SuperDropIndexPair, double> deltas, IReadOnlyDictionary<SuperDropIndexPair, double>? scales = null)
    {
        var n = count;
        if (n < 1) return null;
        if (n == 1) return [new SuperDropMetrePoint(0, 0)];
        var w = new Dictionary<SuperDropIndexPair, double>();
        foreach (var (key, d) in deltas) w[key] = (scales is not null && scales.TryGetValue(key, out var s) ? s : 1.0) / Math.Pow(Math.Max(d, WeightFloor), 2);
        double? Weight(int i, int j) => w.TryGetValue(new SuperDropIndexPair(i, j), out var v) ? v : null;
        double? Delta(int i, int j) => deltas.TryGetValue(new SuperDropIndexPair(i, j), out var v) ? v : null;
        var pts = new SuperDropMetrePoint[n];
        pts[0] = new SuperDropMetrePoint(0, 0);
        for (var k = 1; k < n; k++)
        {
            var r = Math.Max(Delta(0, k) ?? 1.0, 0.5);
            var a = k * GoldenAngle;
            pts[k] = new SuperDropMetrePoint(r * Math.Cos(a), r * Math.Sin(a));
        }
        var m = n - 1;
        var v2 = new double[m][];
        for (var i = 0; i < m; i++) v2[i] = new double[m];
        for (var i = 1; i < n; i++)
            for (var j = 0; j < n; j++)
            {
                if (j == i) continue;
                var wij = Weight(i, j) ?? 0;
                v2[i - 1][i - 1] += wij;
                if (j >= 1) v2[i - 1][j - 1] -= wij;
            }
        var vinv = Invert(v2);
        if (vinv is null) return null;
        for (var iteration = 0; iteration < Iterations; iteration++)
        {
            var bz = new (double X, double Y)[n];
            for (var i = 1; i < n; i++)
            {
                double sx = 0, sy = 0;
                for (var j = 0; j < n; j++)
                {
                    if (j == i || Weight(i, j) is not { } wij || Delta(i, j) is not { } dij) continue;
                    var dx = pts[i].X - pts[j].X;
                    var dy = pts[i].Y - pts[j].Y;
                    var dist = Math.Sqrt(dx * dx + dy * dy);
                    if (dist <= 1e-9) continue;
                    var b = wij * dij / dist;
                    sx += b * dx;
                    sy += b * dy;
                }
                bz[i] = (sx, sy);
            }
            var next = new SuperDropMetrePoint[n];
            next[0] = new SuperDropMetrePoint(0, 0);
            for (var i = 1; i < n; i++)
            {
                double x = 0, y = 0;
                for (var j = 1; j < n; j++) { x += vinv[i - 1][j - 1] * bz[j].X; y += vinv[i - 1][j - 1] * bz[j].Y; }
                next[i] = new SuperDropMetrePoint(x, y);
            }
            pts = next;
        }
        return pts;
    }

    /// <summary>The points reachable from point 0 through known pairs, ascending.</summary>
    public static List<int> Connected(int n, IEnumerable<SuperDropIndexPair> pairs)
    {
        var list = pairs.ToList();
        var seen = new HashSet<int> { 0 };
        var todo = new Stack<int>();
        todo.Push(0);
        while (todo.Count > 0)
        {
            var a = todo.Pop();
            foreach (var p in list)
                foreach (var (x, y) in new[] { (p.I, p.J), (p.J, p.I) })
                    if (x == a && y < n && seen.Add(y)) todo.Push(y);
        }
        return seen.OrderBy(x => x).ToList();
    }

    // Procrustes (§20.7)

    /// <summary><c>p' = k · R(theta) · (x, ±y)</c>.</summary>
    public readonly record struct Transform(bool Reflect, double Theta, double Scale)
    {
        public static Transform Identity => new(false, 0, 1);
        public SuperDropMetrePoint Apply(SuperDropMetrePoint p)
        {
            var x = p.X;
            var y = Reflect ? -p.Y : p.Y;
            var c = Math.Cos(Theta);
            var s = Math.Sin(Theta);
            return new SuperDropMetrePoint(Scale * (c * x - s * y), Scale * (s * x + c * y));
        }
    }

    public static Transform Fit(IReadOnlyList<SuperDropMetrePoint> source, IReadOnlyList<SuperDropMetrePoint> target, bool fitScale, bool allowReflection)
    {
        var ss = source.Sum(p => p.X * p.X + p.Y * p.Y);
        if (source.Count == 0 || ss <= 1e-12 || source.Count != target.Count) return Transform.Identity;
        var tt = target.Sum(p => p.X * p.X + p.Y * p.Y);
        (double Theta, double K, double Residual) One(IReadOnlyList<SuperDropMetrePoint> pts)
        {
            double a = 0, b = 0;
            for (var i = 0; i < pts.Count; i++)
            {
                var s = pts[i];
                var t = target[i];
                a += t.X * s.X + t.Y * s.Y;
                b += s.X * t.Y - s.Y * t.X;
            }
            var theta = Math.Atan2(b, a);
            var mm = Math.Sqrt(a * a + b * b);
            var k = fitScale ? mm / ss : 1.0;
            return (theta, k, tt - 2 * k * mm + k * k * ss);
        }
        var (t0, k0, r0) = One(source);
        if (allowReflection)
        {
            var (t1, k1, r1) = One(source.Select(p => new SuperDropMetrePoint(p.X, -p.Y)).ToList());
            if (r1 < r0 - 1e-9) return new Transform(true, t1, k1);
        }
        return new Transform(false, t0, k0);
    }

    public static SuperDropMetrePoint? Unit(SuperDropMetrePoint p)
    {
        var n = p.Length;
        return n > 1e-12 ? new SuperDropMetrePoint(p.X / n, p.Y / n) : null;
    }

    /// <summary>The direction on the map (y down) of an angle in turns clockwise from the top.</summary>
    public static SuperDropMetrePoint Direction(double turns) => new(Math.Sin(2 * Math.PI * turns), -Math.Cos(2 * Math.PI * turns));

    // The map (§20.8)

    /// <summary>(angle in turns clockwise from the top, 0…1; distance in rings).</summary>
    public static (double Angle, double Distance) Place(SuperDropMetrePoint p)
    {
        var a = Math.Atan2(p.X, -p.Y) / (2 * Math.PI);
        a -= Math.Floor(a);
        return (a, Math.Min(RingMax, Math.Max(RingBase, RingBase + p.Length * RingPerMetre)));
    }

    /// <summary>A node moves only when it is further than max(limit, 20 % of its distance from me) from where it is shown; a new one is placed.</summary>
    public static Dictionary<TId, SuperDropMetrePoint> Threshold<TId>(IReadOnlyDictionary<TId, SuperDropMetrePoint> shown, IReadOnlyDictionary<TId, SuperDropMetrePoint> @new, double limit = MoveThreshold)
        where TId : notnull
    {
        var output = new Dictionary<TId, SuperDropMetrePoint>();
        foreach (var (id, p) in @new)
            output[id] = shown.TryGetValue(id, out var s) && p.DistanceTo(s) <= Math.Max(limit, MoveRelative * s.Length) ? s : p;
        return output;
    }

    /// <summary>
    /// What the app asks for: the layout of the computers that are joined to me through known distances, turned to fit what is already shown
    /// (<paramref name="shown"/>, metres, reflection allowed) or, with no earlier layout, the person's anchors (id → angle in turns; reflection only with
    /// two or more). <paramref name="ids"/> are the other computers, <paramref name="me"/> is the centre. §23.10: <paramref name="edgeScales"/> multiplies
    /// the weight of an edge that came through other computers (0.5^(steps−1)); absent = 1. Computers with no known path to me are left out.
    /// </summary>
    public static Dictionary<string, SuperDropMetrePoint> Arrange(
        string me, IEnumerable<string> ids, IReadOnlyDictionary<SuperDropPairKey, double> pairs, IReadOnlyDictionary<string, SuperDropMetrePoint> shown,
        IReadOnlyDictionary<string, double> anchors, IReadOnlyDictionary<SuperDropPairKey, double>? edgeScales = null)
    {
        var others = ids.Where(i => i != me).Distinct().OrderBy(i => i, StringComparer.Ordinal).ToList();
        var all = new List<string> { me };
        all.AddRange(others);
        var index = new Dictionary<string, int>();
        for (var i = 0; i < all.Count; i++) index[all[i]] = i;
        var deltas = new Dictionary<SuperDropIndexPair, double>();
        foreach (var (key, d) in pairs) if (index.TryGetValue(key.A, out var i) && index.TryGetValue(key.B, out var j)) deltas[new SuperDropIndexPair(i, j)] = d;
        var scales = new Dictionary<SuperDropIndexPair, double>();
        if (edgeScales is not null)
            foreach (var (key, f) in edgeScales) if (index.TryGetValue(key.A, out var i) && index.TryGetValue(key.B, out var j)) scales[new SuperDropIndexPair(i, j)] = f;
        var reach = Connected(all.Count, deltas.Keys);
        if (reach.Count < 2) return new();
        var map = new Dictionary<int, int>();
        for (var k = 0; k < reach.Count; k++) map[reach[k]] = k;
        var sub = new Dictionary<SuperDropIndexPair, double>();
        var subScales = new Dictionary<SuperDropIndexPair, double>();
        foreach (var (key, d) in deltas)
            if (map.TryGetValue(key.I, out var a) && map.TryGetValue(key.J, out var b))
            {
                sub[new SuperDropIndexPair(a, b)] = d;
                if (scales.TryGetValue(key, out var f)) subScales[new SuperDropIndexPair(a, b)] = f;
            }
        var raw = Smacof(reach.Count, sub, subScales);
        if (raw is null) return new();
        var points = new Dictionary<string, SuperDropMetrePoint>();
        for (var k = 0; k < reach.Count; k++) if (reach[k] != 0) points[all[reach[k]]] = raw[k];
        // turn to what is shown
        var common = points.Keys.Where(shown.ContainsKey).OrderBy(x => x, StringComparer.Ordinal).ToList();
        if (common.Count >= 1)
        {
            var t = Fit(common.Select(c => points[c]).ToList(), common.Select(c => shown[c]).ToList(), false, true);
            return points.ToDictionary(p => p.Key, p => t.Apply(p.Value));
        }
        var anchored = anchors.Keys.Where(points.ContainsKey).OrderBy(x => x, StringComparer.Ordinal).ToList();
        if (anchored.Count > 0)
        {
            var src = anchored.Select(id => Unit(points[id])).ToList();
            if (src.All(s => s.HasValue))
            {
                var t = Fit(src.Select(s => s!.Value).ToList(), anchored.Select(id => Direction(anchors[id])).ToList(), false, anchored.Count >= 2);
                return points.ToDictionary(p => p.Key, p => t.Apply(p.Value));
            }
        }
        return points;
    }
}
