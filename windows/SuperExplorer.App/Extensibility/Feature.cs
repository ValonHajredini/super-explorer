using System.Reflection;

namespace SuperExplorer.App.Extensibility;

/// <summary>
/// One feature of the app: add a subclass in your own <c>Features\&lt;Name&gt;\</c> folder and it is found at launch — there is no
/// list to edit. <see cref="Register"/> runs once, before the first window, and contributes to the <see cref="AppRegistry"/>.
/// </summary>
public abstract class Feature
{
    public abstract void Register(AppRegistry app);
}

public static class FeatureLoader
{
    /// <summary>Registers every <see cref="Feature"/> of this assembly, by class name, so the order is the same every launch.</summary>
    public static IReadOnlyList<string> Load(AppRegistry app)
    {
        var types = Assembly.GetExecutingAssembly().GetTypes()
            .Where(t => t.IsSubclassOf(typeof(Feature)) && !t.IsAbstract)
            .OrderBy(t => t.Name, StringComparer.Ordinal)
            .ToList();
        foreach (var type in types) ((Feature)Activator.CreateInstance(type)!).Register(app);
        return types.Select(t => t.Name).ToList();
    }
}
