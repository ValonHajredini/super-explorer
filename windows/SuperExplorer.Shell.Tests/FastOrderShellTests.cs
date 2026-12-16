using System.Diagnostics;
using SuperExplorer.Core;
using Xunit.Abstractions;

namespace SuperExplorer.Shell.Tests;

/// <summary>The fast pass for big folders against the shell's own order.</summary>
public class FastOrderShellTests(ITestOutputHelper output)
{
    private static readonly string[] Pieces =
        ["a", "B", "c", "0", "1", "00", "10", "2", " ", "-", "'", "_", ".", "(", ")", "~", "+", "=", "!", "#", "&", ",", ";", "@", "[", "]", "^", "`", "{", "}", "$", "%"];

    [Fact]
    public void TheFastRulesPutPlainNamesAsTheShellDoes()
    {
        var random = new Random(5);
        string Name() => string.Concat(Enumerable.Range(0, random.Next(1, 7)).Select(_ => Pieces[random.Next(Pieces.Length)]));
        int agree = 0, total = 200_000;
        for (var i = 0; i < total; i++)
        {
            string a = Name(), b = Name();
            if (Math.Sign(FastOrder.Ascii(a, b)) == Math.Sign(LogicalNameComparer.Instance.Compare(a, b))) agree++;
        }
        output.WriteLine($"{agree} of {total} pairs of punctuation-heavy names agree with StrCmpLogicalW");
        // a disagreement costs a few comparisons in the second pass, never a wrong order
        Assert.True(agree > total * 0.98, $"{agree} of {total}");
    }

    [Fact]
    public void AHundredThousandNames()
    {
        var random = new Random(9);
        var entries = Enumerable.Range(0, 100_000).Select(i =>
        {
            var name = (i % 3) switch { 0 => $"file {random.Next(1_000_000)}.txt", 1 => $"IMG_{i:000000}.jpg", _ => $"Report-{random.Next(9999)} ({i}).pdf" };
            return new FileEntry { Path = @"C:\t\" + name + i, Name = name, Size = random.Next(1000), Kind = "File" };
        }).ToList();

        var clock = Stopwatch.StartNew();
        var sorted = ExplorerOrder.Sorted(entries, SortSpec.Default, names: LogicalNameComparer.Instance);
        var fast = clock.ElapsedMilliseconds;
        clock.Restart();
        var plain = entries.ToList();
        plain.Sort((a, b) =>
        {
            var order = LogicalNameComparer.Instance.Compare(a.Name, b.Name);
            return order != 0 ? order : string.CompareOrdinal(a.Path, b.Path);
        });
        output.WriteLine($"100,000 names: {fast} ms with the fast pass, {clock.ElapsedMilliseconds} ms with the shell's comparison alone");
        Assert.Equal(plain.Select(e => e.Path), sorted.Select(e => e.Path));
    }
}
