using System.Text.Json;

namespace SuperExplorer.Core.SuperDrop;

/// <summary>Where a person put a computer on the map (§17.1): angle in turns clockwise from the top, distance in rings.</summary>
public readonly record struct SuperDropPlacement(double Angle, double Distance);

/// <summary>A point on the map in points, this computer at (0,0), x right, y down.</summary>
public readonly record struct SuperDropPoint(double X, double Y);

/// <summary>Where computers sit by themselves (§5): rings of 8, 16, 24 … places, given out lowest first.</summary>
public static class SuperDropMapSlots
{
    public static int Capacity(int ring) => 8 * (ring + 1);

    public static (int Ring, int Index, int Count) Position(int slot)
    {
        var rest = slot;
        var ring = 0;
        while (true)
        {
            var count = Capacity(ring);
            if (rest < count) return (ring, rest, count);
            rest -= count;
            ring++;
        }
    }

    public static int NextFree(ISet<int> taken)
    {
        var slot = 0;
        while (taken.Contains(slot)) slot++;
        return slot;
    }

    /// <summary>The recommended angle of a slot, turns clockwise from the top (§5).</summary>
    public static double Angle(int slot)
    {
        var (ring, index, count) = Position(slot);
        var step = 1.0 / count;
        var place = SpreadPlace(index, count);
        var turn = (place + (ring % 2 == 1 ? 0.5 : 0.0)) * step + 0.25;
        return turn % 1.0;
    }

    /// <summary>The index-th number of 0, 4, 2, 6, 1, 5, 3, 7 … (bit reversal over the places that exist).</summary>
    public static int SpreadPlace(int index, int count)
    {
        var width = 1;
        while ((1 << width) < count) width++;
        var found = 0;
        for (var k = 0; k < (1 << width); k++)
        {
            var reversed = 0;
            for (var bit = 0; bit < width; bit++) if ((k & (1 << bit)) != 0) reversed |= 1 << (width - 1 - bit);
            if (reversed >= count) continue;
            if (found == index) return reversed;
            found++;
        }
        return index % Math.Max(count, 1);
    }
}

/// <summary>The geometry and rules of free places (§17.2–§17.3). Pure; both apps run samples/placements.json through it.</summary>
public sealed class SuperDropArrangement
{
    public const double MinDistance = 0.5, MaxDistance = 3.0;
    public const double FirstRadiusX = 160, FirstRadiusY = 140, RingStepX = 140, RingStepY = 130;
    public const double NodeWidth = 150, NodeHeight = 114, NodeCentreOffset = 19;
    public const double MeWidth = 150, MeHeight = 177;
    public static readonly SuperDropPoint MeCentre = new(0, 40.5);
    public const double Tolerance = 20, SearchStep = 10, SearchReach = 700, KeyboardStep = 40;

    public double Shrink { get; }

    public SuperDropArrangement(double shrink = 1) => Shrink = Math.Min(1, Math.Max(0.1, shrink));

    public (double X, double Y) Radii(double distance) =>
        (FirstRadiusX * Shrink + RingStepX * (distance - 1), FirstRadiusY * Shrink + RingStepY * (distance - 1));

    public SuperDropPoint Point(SuperDropPlacement p)
    {
        var turn = p.Angle * 2 * Math.PI;
        var r = Radii(p.Distance);
        return new(Math.Sin(turn) * r.X, -Math.Cos(turn) * r.Y);
    }

    /// <summary>The place a point is at, found by bisection; both numbers rounded to 4 decimals.</summary>
    public SuperDropPlacement PlacementAt(SuperDropPoint point)
    {
        if (point.X == 0 && point.Y == 0) return new(0, 0);
        double low = -2, high = 12;
        for (var i = 0; i < 60; i++)
        {
            var mid = (low + high) / 2;
            var r = Radii(mid);
            if (r.X <= 0 || r.Y <= 0) { low = mid; continue; }
            var f = (point.X / r.X) * (point.X / r.X) + (point.Y / r.Y) * (point.Y / r.Y) - 1;
            if (f > 0) low = mid; else high = mid;
        }
        var u = (low + high) / 2;
        var rr = Radii(u);
        var turn = Math.Atan2(point.X / Math.Max(rr.X, 1e-9), -point.Y / Math.Max(rr.Y, 1e-9)) / (2 * Math.PI);
        if (turn < 0) turn += 1;
        return new(Round4(turn % 1.0), Round4(u));
    }

    public SuperDropPlacement Clamped(SuperDropPlacement p)
    {
        var angle = double.IsFinite(p.Angle) ? p.Angle % 1.0 : 0;
        if (angle < 0) angle += 1;
        var distance = double.IsFinite(p.Distance) ? Math.Min(MaxDistance, Math.Max(MinDistance, p.Distance)) : 1;
        return new(Round4(angle), Round4(distance));
    }

    public static double Round4(double v) => Math.Round(v * 10000, MidpointRounding.AwayFromZero) / 10000;

    public bool Collides(SuperDropPoint point, IReadOnlyList<SuperDropPoint> others)
    {
        var w = (NodeWidth + MeWidth) / 2;
        var h = (NodeHeight + MeHeight) / 2;
        if (Math.Abs(point.X - MeCentre.X) < w && Math.Abs(point.Y + NodeCentreOffset - MeCentre.Y) < h) return true;
        return others.Any(o => BlocksCollide(point, o));
    }

    public static bool BlocksCollide(SuperDropPoint a, SuperDropPoint b) =>
        Math.Abs(a.X - b.X) < NodeWidth - Tolerance && Math.Abs(a.Y - b.Y) < NodeHeight - Tolerance;

    private static readonly Lazy<(int Dx, int Dy)[]> Offsets = new(() =>
    {
        var reach = (int)(SearchReach / SearchStep);
        var list = new List<(int Dx, int Dy)>();
        for (var dy = -reach; dy <= reach; dy++)
            for (var dx = -reach; dx <= reach; dx++)
                if (dx != 0 || dy != 0) list.Add((dx, dy));
        list.Sort((a, b) =>
        {
            var da = a.Dx * a.Dx + a.Dy * a.Dy;
            var db = b.Dx * b.Dx + b.Dy * b.Dy;
            if (da != db) return da.CompareTo(db);
            if (a.Dy != b.Dy) return a.Dy.CompareTo(b.Dy);
            return a.Dx.CompareTo(b.Dx);
        });
        return list.ToArray();
    });

    /// <summary>Where a computer dropped at <paramref name="wanted"/> ends up: itself when free, else the nearest free place (§17.2).</summary>
    public SuperDropPlacement Settle(SuperDropPlacement wanted, IReadOnlyList<SuperDropPoint> others)
    {
        var first = Clamped(wanted);
        var origin = Point(first);
        if (!Collides(origin, others)) return first;
        foreach (var (dx, dy) in Offsets.Value)
        {
            var candidate = new SuperDropPoint(origin.X + dx * SearchStep, origin.Y + dy * SearchStep);
            var place = PlacementAt(candidate);
            if (place.Distance < MinDistance || place.Distance > MaxDistance) continue;
            var rounded = Clamped(place);
            if (!Collides(Point(rounded), others)) return rounded;
        }
        return first;
    }

    public SuperDropPlacement Moved(SuperDropPlacement placement, double dx, double dy, IReadOnlyList<SuperDropPoint> others)
    {
        var here = Point(placement);
        return Settle(PlacementAt(new(here.X + dx * KeyboardStep, here.Y + dy * KeyboardStep)), others);
    }

    public SuperDropPlacement SteppedAlongRay(SuperDropPlacement placement, bool closer, IReadOnlyList<SuperDropPoint> others)
    {
        var here = Point(placement);
        var length = Math.Max(1, Math.Sqrt(here.X * here.X + here.Y * here.Y));
        var sign = closer ? -1.0 : 1.0;
        return Moved(placement, sign * here.X / length, sign * here.Y / length, others);
    }

    /// <summary>The point of an automatic slot: its ring is distance ring + 1.</summary>
    public SuperDropPoint PointOfSlot(int slot)
    {
        var ring = SuperDropMapSlots.Position(slot).Ring;
        return Point(new(SuperDropMapSlots.Angle(slot), ring + 1));
    }

    /// <summary>The lowest slot not taken and not too close to a hand-placed computer (§17.2).</summary>
    public int NextFreeSlot(ISet<int> taken, IReadOnlyList<SuperDropPoint> placed)
    {
        var slot = 0;
        while (true)
        {
            if (!taken.Contains(slot) && !placed.Any(p => BlocksCollide(PointOfSlot(slot), p))) return slot;
            slot++;
        }
    }
}

/// <summary>The clone rule (§3.3).</summary>
public static class SuperDropCloneRule
{
    public enum Verdict { MakeNew, Keep, Cloned, Off }

    /// <summary>
    /// The identity file may exist but not open (§3.3, Windows: the DPAPI blob; the hardware identity stands in clear beside it). Unreadable and other
    /// hardware = a clone (new key, the old file kept aside); unreadable on the same hardware, or with no hardware to compare = off, with a reason.
    /// </summary>
    public static Verdict DecideIdentity(bool exists, bool readable, string? storedHardware, string? currentHardware)
    {
        if (!exists) return Verdict.MakeNew;
        if (readable) return Decide(true, storedHardware, currentHardware);
        var known = !string.IsNullOrEmpty(storedHardware) && !string.IsNullOrEmpty(currentHardware);
        return known && SuperDropHelloText.AsciiLower(storedHardware!) != SuperDropHelloText.AsciiLower(currentHardware!) ? Verdict.Cloned : Verdict.Off;
    }

    public static Verdict Decide(bool hasKey, string? storedHardware, string? currentHardware)
    {
        if (!hasKey) return Verdict.MakeNew;
        if (string.IsNullOrEmpty(currentHardware)) return Verdict.Keep;
        if (string.IsNullOrEmpty(storedHardware)) return Verdict.Keep;
        return SuperDropHelloText.AsciiLower(storedHardware) == SuperDropHelloText.AsciiLower(currentHardware) ? Verdict.Keep : Verdict.Cloned;
    }
}

/// <summary>What is remembered about one computer's place on this map (§17.1): never sent anywhere.</summary>
public sealed class SuperDropArrangementEntry
{
    public SuperDropId Id { get; init; } = null!;
    public SuperDropPlacement? Placement { get; set; }
    public DateTimeOffset Seen { get; set; }
    public string? OS { get; set; }
    public string? Model { get; set; }
}

/// <summary>The remembered places, by ID (§17.1): at most 500, the one unseen longest goes first; a bad entry never costs the good ones.</summary>
public sealed class SuperDropArrangementBook
{
    public const int MaxEntries = 500;
    private List<SuperDropArrangementEntry> _entries = [];

    public IReadOnlyList<SuperDropArrangementEntry> Entries => _entries;

    public SuperDropArrangementEntry? Entry(SuperDropId id) => _entries.FirstOrDefault(e => e.Id == id);
    public SuperDropPlacement? PlacementOf(SuperDropId id) => Entry(id)?.Placement;

    public Dictionary<SuperDropId, SuperDropPlacement> Placements =>
        _entries.Where(e => e.Placement is not null).GroupBy(e => e.Id).ToDictionary(g => g.Key, g => g.First().Placement!.Value);

    public void NoteSeen(SuperDropId id, DateTimeOffset at, string? os, string? model)
    {
        if (Entry(id) is { } e)
        {
            if (at > e.Seen) e.Seen = at;
            e.OS = os;
            e.Model = model;
        }
        else _entries.Add(new() { Id = id, Seen = at, OS = os, Model = model });
        Bound();
    }

    public void SetPlacement(SuperDropPlacement? placement, SuperDropId id, DateTimeOffset at)
    {
        if (Entry(id) is { } e)
        {
            e.Placement = placement;
            if (placement is not null && at > e.Seen) e.Seen = at;
        }
        else if (placement is not null) _entries.Add(new() { Id = id, Placement = placement, Seen = at });
        Bound();
    }

    public void ResetPlacements() { foreach (var e in _entries) e.Placement = null; }
    public void Forget(SuperDropId id) => _entries.RemoveAll(e => e.Id == id);

    private void Bound()
    {
        if (_entries.Count <= MaxEntries) return;
        var keep = _entries.Select((e, i) => (e, i)).OrderByDescending(x => x.e.Seen).ThenByDescending(x => x.i)
            .Take(MaxEntries).Select(x => x.i).Order().ToList();
        _entries = keep.Select(i => _entries[i]).ToList();
    }

    public string ToJson()
    {
        using var stream = new MemoryStream();
        using (var w = new Utf8JsonWriter(stream))
        {
            w.WriteStartObject();
            w.WriteStartArray("entries");
            foreach (var e in _entries)
            {
                w.WriteStartObject();
                w.WriteString("id", e.Id.Text);
                if (e.Placement is { } p)
                {
                    w.WriteStartObject("placement");
                    w.WriteNumber("angle", p.Angle);
                    w.WriteNumber("distance", p.Distance);
                    w.WriteEndObject();
                }
                w.WriteNumber("seen", Math.Round((double)e.Seen.ToUnixTimeSeconds()));
                if (e.OS is not null) w.WriteString("os", e.OS);
                if (e.Model is not null) w.WriteString("model", e.Model);
                w.WriteEndObject();
            }
            w.WriteEndArray();
            w.WriteEndObject();
        }
        return System.Text.Encoding.UTF8.GetString(stream.ToArray());
    }

    /// <summary>Lenient: a damaged entry is dropped, a damaged file is no entries. Never throws.</summary>
    public static SuperDropArrangementBook FromJson(string? json)
    {
        var book = new SuperDropArrangementBook();
        if (string.IsNullOrWhiteSpace(json)) return book;
        try
        {
            using var doc = JsonDocument.Parse(json);
            if (doc.RootElement.ValueKind != JsonValueKind.Object || !doc.RootElement.TryGetProperty("entries", out var list) || list.ValueKind != JsonValueKind.Array) return book;
            var seen = new HashSet<SuperDropId>();
            foreach (var item in list.EnumerateArray())
            {
                var entry = ReadEntry(item);
                if (entry is not null && seen.Add(entry.Id)) book._entries.Add(entry);
            }
            book.Bound();
        }
        catch (JsonException) { }
        return book;
    }

    private static SuperDropArrangementEntry? ReadEntry(JsonElement item)
    {
        if (item.ValueKind != JsonValueKind.Object) return null;
        if (!item.TryGetProperty("id", out var idEl) || idEl.ValueKind != JsonValueKind.String || !SuperDropId.TryParse(idEl.GetString(), out var id)) return null;
        SuperDropPlacement? placement = null;
        if (item.TryGetProperty("placement", out var p) && p.ValueKind == JsonValueKind.Object
            && p.TryGetProperty("angle", out var a) && a.ValueKind == JsonValueKind.Number && a.TryGetDouble(out var angle)
            && p.TryGetProperty("distance", out var d) && d.ValueKind == JsonValueKind.Number && d.TryGetDouble(out var distance)
            && double.IsFinite(angle) && double.IsFinite(distance))
            placement = new SuperDropArrangement().Clamped(new(angle, distance));
        double seen = 0;
        if (item.TryGetProperty("seen", out var s) && s.ValueKind == JsonValueKind.Number && s.TryGetDouble(out var sv) && double.IsFinite(sv)) seen = sv;
        string? os = null, model = null;
        if (item.TryGetProperty("os", out var o) && o.ValueKind == JsonValueKind.String && o.GetString() is { } os1 && System.Text.Encoding.UTF8.GetByteCount(os1) <= 16) os = os1;
        if (item.TryGetProperty("model", out var m) && m.ValueKind == JsonValueKind.String) model = SuperDropName.Model(m.GetString());
        var seenDate = double.IsFinite(seen) && Math.Abs(seen) < 1e11 ? DateTimeOffset.FromUnixTimeSeconds((long)seen) : DateTimeOffset.FromUnixTimeSeconds(0);
        return new() { Id = id, Placement = placement, Seen = seenDate, OS = os, Model = model };
    }
}

/// <summary>This computer's own name and colour (§17.6): a local setting; the wire carries <c>n</c> and <c>c</c>.</summary>
public sealed record SuperDropProfile
{
    public string? Name { get; }
    public string? Colour { get; }

    public SuperDropProfile(string? name = null, string? colour = null)
    {
        Name = SuperDropName.Normalized(name ?? "");
        Colour = colour is null ? null : SuperDropIdenticon.HueNameOf(colour);
    }

    /// <summary>Whether typing more would be cut: the cleaned text is at the 63-byte limit.</summary>
    public static bool IsAtLimit(string text) => System.Text.Encoding.UTF8.GetByteCount(SuperDropName.Clean(text)) >= SuperDropName.MaxNameBytes;

    /// <summary>The chosen name, else the system's computer name, else "Computer" + the short ID.</summary>
    public string EffectiveName(string computerName, SuperDropId id)
    {
        if (Name is { } n) return n;
        var system = SuperDropName.Clean(computerName);
        return system.Length == 0 ? SuperDropName.Fallback(id) : system;
    }

    public string ToJson() => JsonSerializer.Serialize(new Dictionary<string, string?> { ["name"] = Name, ["colour"] = Colour }.Where(p => p.Value is not null).ToDictionary(p => p.Key, p => p.Value));

    public static SuperDropProfile FromJson(string? json)
    {
        if (string.IsNullOrWhiteSpace(json)) return new();
        try
        {
            using var doc = JsonDocument.Parse(json);
            if (doc.RootElement.ValueKind != JsonValueKind.Object) return new();
            string? Str(string k) => doc.RootElement.TryGetProperty(k, out var e) && e.ValueKind == JsonValueKind.String ? e.GetString() : null;
            return new(Str("name"), Str("colour"));
        }
        catch (JsonException) { return new(); }
    }
}

/// <summary>"Last seen 2 hours ago" (§17.3): the structure is fixed, the relative words are the app's own. A date in the future reads "just now".</summary>
public static class SuperDropLastSeen
{
    public static string Relative(DateTimeOffset seen, DateTimeOffset now)
    {
        var span = now - (seen < now ? seen : now);
        if (span < TimeSpan.FromMinutes(1)) return "just now";
        if (span < TimeSpan.FromHours(1)) return Plural((int)span.TotalMinutes, "minute");
        if (span < TimeSpan.FromDays(1)) return Plural((int)span.TotalHours, "hour");
        if (span < TimeSpan.FromDays(2)) return "yesterday";
        return Plural((int)span.TotalDays, "day");
    }

    private static string Plural(int n, string unit) => n == 1 ? $"1 {unit} ago" : $"{n} {unit}s ago";

    public static string Text(DateTimeOffset seen, DateTimeOffset now) => "Last seen " + Relative(seen, now);
}
