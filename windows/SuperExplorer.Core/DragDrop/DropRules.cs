namespace SuperExplorer.Core;

/// <summary>What a drag source offers to do with what it drags (OLE's DROPEFFECT, as Explorer's sources offer them).</summary>
[Flags]
public enum DropEffects { None = 0, Copy = 1, Move = 2, Link = 4, All = Copy | Move | Link }

/// <summary>The keys held at the drop. Alt, or Ctrl and Shift together, ask for a shortcut.</summary>
public readonly record struct DropKeys(bool Ctrl, bool Shift, bool Alt)
{
    public static readonly DropKeys None = new(false, false, false);
    public bool WantsLink => Alt || Ctrl && Shift;
}

public enum DropMode { Move, Copy, Link }

/// <summary>Why a drop does what it does, when it is not the plain default (a move within a drive).</summary>
public enum DropReason { Ctrl, Shift, Alt, OtherDrive, OnlyCopy, OnlyMove }

public sealed record DropChoice(DropMode Mode, DropReason? Reason = null);

/// <summary>
/// Who a file is, whatever its path says: the volume's serial number and the file's id on it. A drive without lasting ids has
/// the volume and the (resolved, lower-cased) path in its place — the same file is then still the same file.
/// </summary>
public readonly record struct FileIdentity(uint Volume, string Key);

/// <summary>What the disk says about one path.</summary>
public sealed record FileFacts(FileIdentity Identity, bool IsDirectory, bool IsLink);

/// <summary>The disk, for the rules. The app's is in <c>SuperExplorer.Shell</c>; a test's is a table.</summary>
public interface IFileProbe
{
    /// <summary>Null when nothing is there. A link is itself unless <paramref name="followLink"/>.</summary>
    FileFacts? Look(string path, bool followLink);

    /// <summary>The path with every link resolved, as the disk spells it.</summary>
    string RealPath(string path);
}

/// <summary>Why a drop is not offered at all (no highlight, the "no" cursor, nothing happens when it is let go).</summary>
public enum DropRefusal { NothingDragged, NotAFolder, AlreadyThere, IntoItself, Unsupported }

/// <summary>What a drop onto one folder would act on.</summary>
public sealed record DropResolution(IReadOnlyList<string> Items, bool CrossesDrives, DropRefusal? Refusal)
{
    public bool IsAccepted => Refusal == null && Items.Count > 0;
}

public abstract record DropDecision
{
    public sealed record Refused(DropRefusal Why) : DropDecision;

    public sealed record Accepted(IReadOnlyList<string> Items, DropChoice Choice) : DropDecision;

    public bool IsAccepted => this is Accepted;

    public string Describe() => this switch
    {
        Accepted a => a.Choice.Mode.ToString().ToLowerInvariant(),
        Refused r => "refused:" + r.Why,
        _ => "",
    };
}

public static class DropRules
{
    /// <summary>
    /// Move, copy or shortcut? Explorer's rules: Ctrl copies, Shift moves, Alt (or Ctrl+Shift) makes a shortcut. With no key a drop
    /// within a drive moves and one from another drive copies. A key the source does not allow is no drop; a default it does not
    /// allow gives way to the other one. Null: nothing this app does is on offer.
    /// </summary>
    public static DropChoice? Choose(DropEffects offered, DropKeys keys, bool crossesDrives)
    {
        var canCopy = offered.HasFlag(DropEffects.Copy);
        var canMove = offered.HasFlag(DropEffects.Move);
        if (keys.WantsLink) return offered.HasFlag(DropEffects.Link) ? new DropChoice(DropMode.Link, DropReason.Alt) : null;
        if (keys.Ctrl) return canCopy ? new DropChoice(DropMode.Copy, DropReason.Ctrl) : null;
        if (keys.Shift) return canMove ? new DropChoice(DropMode.Move, DropReason.Shift) : null;
        if (canCopy && canMove)
            return crossesDrives ? new DropChoice(DropMode.Copy, DropReason.OtherDrive) : new DropChoice(DropMode.Move);
        if (canCopy) return new DropChoice(DropMode.Copy, DropReason.OnlyCopy);
        if (canMove) return new DropChoice(DropMode.Move, DropReason.OnlyMove);
        return null;
    }

    /// <summary>
    /// What a drag carries, looked up once (a drag asks about every folder it passes over): who each item is and who holds it. An
    /// item inside another dragged folder travels with that folder and is not a second thing.
    /// </summary>
    public sealed class SourceFacts
    {
        private sealed record Item(string Path, FileIdentity Identity, bool IsDirectory, FileIdentity? Parent);

        private readonly List<Item> items = [];
        private readonly HashSet<FileIdentity> folders = [];

        public SourceFacts(IEnumerable<string> paths, IFileProbe probe)
        {
            var seen = new HashSet<string>(PathUtil.Comparer);
            var found = new List<Item>();
            foreach (var raw in paths)
            {
                var path = PathUtil.Normalize(raw);
                if (path.Length == 0 || PathUtil.IsRoot(path) || !seen.Add(path)) continue;
                if (probe.Look(path, followLink: false) is not { } facts) continue; // gone: nothing to move
                var parent = probe.Look(PathUtil.Parent(path), followLink: true)?.Identity;
                found.Add(new Item(path, facts.Identity, facts.IsDirectory && !facts.IsLink, parent));
            }
            var directories = found.Where(i => i.IsDirectory).ToList();
            foreach (var item in found)
                if (!directories.Any(d => !ReferenceEquals(d, item) && PathUtil.IsInside(item.Path, d.Path)
                        && Holds(d.Identity, PathUtil.Parent(item.Path), probe)))
                    items.Add(item);
            foreach (var item in items.Where(i => i.IsDirectory)) folders.Add(item.Identity);
        }

        public IReadOnlyList<string> Paths => items.Select(i => i.Path).ToList();
        public bool IsEmpty => items.Count == 0;

        /// <summary>What a drop onto <paramref name="destination"/> would act on.</summary>
        public DropResolution Resolve(string destination, IFileProbe probe)
        {
            if (items.Count == 0) return new DropResolution([], false, DropRefusal.NothingDragged);
            if (probe.Look(destination, followLink: true) is not { IsDirectory: true } target)
                return new DropResolution([], false, DropRefusal.NotAFolder);
            // the target is a dragged folder or lies inside one: that folder would go into itself
            if (folders.Count > 0 && (folders.Contains(target.Identity) || HoldsAny(destination, probe)))
                return new DropResolution([], false, DropRefusal.IntoItself);
            var acting = new List<string>();
            var crosses = false;
            foreach (var item in items)
            {
                if (item.Parent == target.Identity) continue; // already there
                acting.Add(item.Path);
                if (item.Identity.Volume != target.Identity.Volume) crosses = true;
            }
            return acting.Count == 0 ? new DropResolution([], false, DropRefusal.AlreadyThere) : new DropResolution(acting, crosses, null);
        }

        /// <summary>The folder or one of the folders above it (as the disk spells them) is a dragged folder: by identity, not by name.</summary>
        private bool HoldsAny(string destination, IFileProbe probe)
        {
            for (var at = PathUtil.Normalize(probe.RealPath(destination)); at.Length > 0; at = PathUtil.Parent(at))
            {
                if (probe.Look(at, followLink: true) is { } here && folders.Contains(here.Identity)) return true;
                if (PathUtil.IsRoot(at)) break;
            }
            return false;
        }

        private static bool Holds(FileIdentity folder, string below, IFileProbe probe)
        {
            for (var at = PathUtil.Normalize(probe.RealPath(below)); at.Length > 0; at = PathUtil.Parent(at))
            {
                if (probe.Look(at, followLink: true) is { } here && here.Identity == folder) return true;
                if (PathUtil.IsRoot(at)) break;
            }
            return false;
        }
    }

    /// <summary>Everything a drop onto one folder comes to: refused, or these items moved, copied or linked.</summary>
    public static DropDecision Decide(SourceFacts facts, string destination, DropEffects offered, DropKeys keys, IFileProbe probe)
    {
        var resolution = facts.Resolve(destination, probe);
        if (resolution.Refusal is { } refusal) return new DropDecision.Refused(refusal);
        return Choose(offered, keys, resolution.CrossesDrives) is { } choice
            ? new DropDecision.Accepted(resolution.Items, choice)
            : new DropDecision.Refused(DropRefusal.Unsupported);
    }
}
