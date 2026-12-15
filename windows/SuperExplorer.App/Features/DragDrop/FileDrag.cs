using Windows.ApplicationModel.DataTransfer;
using Windows.ApplicationModel.DataTransfer.DragDrop;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.DragDrop;

/// <summary>
/// The drag of files that began in this app. The paths are kept here, not only in the data package: a drop target answers a drag
/// many times a second and reading storage items back asks the system each time; an own drag needs no asking. What goes to other
/// programs is the package's storage items, which Explorer and every other drop target read.
/// </summary>
internal static class FileDrag
{
    /// <summary>Marks a package as this process's drag.</summary>
    public const string Format = "SuperExplorer.Files";

    public static IReadOnlyList<string>? Own { get; private set; }
    public static int Started { get; private set; }

    public static void Begin(IReadOnlyList<string> paths)
    {
        Own = paths;
        Started++;
    }

    public static void End() => Own = null;

    public static bool IsOwn(DataPackageView data) => Own != null && data.Contains(Format);

    public static DropKeys KeysOf(DragDropModifiers modifiers) =>
        new(modifiers.HasFlag(DragDropModifiers.Control), modifiers.HasFlag(DragDropModifiers.Shift), modifiers.HasFlag(DragDropModifiers.Alt));

    public static DropEffects Effects(DataPackageOperation allowed) =>
        (allowed.HasFlag(DataPackageOperation.Copy) ? DropEffects.Copy : 0)
        | (allowed.HasFlag(DataPackageOperation.Move) ? DropEffects.Move : 0)
        | (allowed.HasFlag(DataPackageOperation.Link) ? DropEffects.Link : 0);

    /// <summary>
    /// What the source is told. Never "move" to another program, also for a move: the app moves the files itself, and a source told
    /// "move" may delete what it believes were copied. Our own drag is told the truth, which gives the right cursor.
    /// </summary>
    public static DataPackageOperation Answer(DropChoice choice, DataPackageOperation allowed, bool own)
    {
        if (choice.Mode == DropMode.Link)
            return allowed.HasFlag(DataPackageOperation.Link) ? DataPackageOperation.Link : DataPackageOperation.None;
        if (own && choice.Mode == DropMode.Move && allowed.HasFlag(DataPackageOperation.Move)) return DataPackageOperation.Move;
        return allowed.HasFlag(DataPackageOperation.Copy) ? DataPackageOperation.Copy
            : allowed.HasFlag(DataPackageOperation.Link) ? DataPackageOperation.Link
            : DataPackageOperation.None;
    }

    /// <summary>Explorer's words under the cursor.</summary>
    public static string Caption(DropChoice choice, string folderName) => choice.Mode switch
    {
        DropMode.Move => $"Move to {folderName}",
        DropMode.Copy => $"Copy to {folderName}",
        _ => $"Create shortcut in {folderName}",
    };

    /// <summary>The files an incoming drag carries, as paths. Empty for what has no path (inside a phone, an archive).</summary>
    public static async Task<IReadOnlyList<string>> ReadAsync(DataPackageView data)
    {
        if (IsOwn(data)) return Own!;
        if (!data.Contains(StandardDataFormats.StorageItems)) return [];
        try
        {
            var items = await data.GetStorageItemsAsync();
            var paths = items.Select(i => i.Path).Where(p => p.Length > 0).ToList();
            return paths.Count == items.Count ? paths : [];
        }
        catch (System.Runtime.InteropServices.COMException) { return []; }
    }
}
