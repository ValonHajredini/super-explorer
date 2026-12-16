namespace SuperExplorer.Core;

/// <summary>Something a feature adds to one of the app's contribution points: it has a unique id and an order (lower first).</summary>
public interface IContribution
{
    string Id { get; }
    int Order { get; }
}

/// <summary>
/// One contribution point: what features registered, by <see cref="IContribution.Order"/> (ties keep registration order).
/// Ids are unique — two features picking the same id is a bug: the second one is refused and remembered in
/// <see cref="RefusedIds"/> (the app fails loudly on those in a debug build). Prefix ids with the feature: <c>launcher.bar</c>.
/// </summary>
public sealed class ContributionList<T> where T : IContribution
{
    private readonly List<T> registered = [];
    private readonly Dictionary<string, T> byId = new(StringComparer.Ordinal);
    private readonly List<string> refused = [];
    private List<T>? ordered;

    /// <summary>Adds a contribution; false (and nothing added) when the id is taken.</summary>
    public bool Add(T contribution)
    {
        if (byId.ContainsKey(contribution.Id))
        {
            refused.Add(contribution.Id);
            return false;
        }
        registered.Add(contribution);
        byId[contribution.Id] = contribution;
        ordered = null;
        return true;
    }

    /// <summary>Adds a contribution, taking the place of one with the same id when <paramref name="replacing"/> says that one may go (a placeholder).</summary>
    public bool Add(T contribution, Func<T, bool> replacing)
    {
        if (byId.TryGetValue(contribution.Id, out var existing) && replacing(existing))
        {
            registered[registered.IndexOf(existing)] = contribution;
            byId[contribution.Id] = contribution;
            ordered = null;
            return true;
        }
        return Add(contribution);
    }

    /// <summary>Everything registered, lowest order first.</summary>
    public IReadOnlyList<T> Items => ordered ??= registered
        .Select((item, index) => (item, index)).OrderBy(pair => pair.item.Order).ThenBy(pair => pair.index).Select(pair => pair.item).ToList();

    public T? this[string id] => byId.GetValueOrDefault(id);
    public int Count => registered.Count;
    public IReadOnlyList<string> RefusedIds => refused;
}
