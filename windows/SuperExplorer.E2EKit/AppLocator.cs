using System.Reflection.Metadata;
using System.Reflection.PortableExecutable;
using System.Runtime.CompilerServices;

namespace SuperExplorer.E2EKit;

/// <summary>Finds the built app and the repo. <c>SE_APP_PATH</c> names another exe; <c>SE_REPO_ROOT</c> another repo (as on the Mac).</summary>
public static class AppLocator
{
    /// <summary>The <c>windows</c> folder of the repo that holds this source file.</summary>
    public static string WindowsRoot([CallerFilePath] string sourceFile = "")
    {
        var fromEnvironment = Environment.GetEnvironmentVariable("SE_REPO_ROOT");
        if (!string.IsNullOrEmpty(fromEnvironment)) return Path.Combine(fromEnvironment, "windows");
        return Path.GetFullPath(Path.Combine(Path.GetDirectoryName(sourceFile)!, ".."));
    }

    /// <summary>Where e2e tests save their pictures: <c>windows/docs/screenshots</c>.</summary>
    public static string ScreenshotFolder() => Path.Combine(WindowsRoot(), "docs", "screenshots");

    /// <summary>The app's exe: <c>SE_APP_PATH</c>, else the newest <c>SuperExplorer.exe</c> under the app project's <c>bin</c> folder.</summary>
    public static string AppPath()
    {
        var fromEnvironment = Environment.GetEnvironmentVariable("SE_APP_PATH");
        if (!string.IsNullOrEmpty(fromEnvironment)) return fromEnvironment;
        var bin = Path.Combine(WindowsRoot(), "SuperExplorer.App", "bin");
        var newest = Directory.Exists(bin)
            ? new DirectoryInfo(bin).EnumerateFiles("SuperExplorer.exe", SearchOption.AllDirectories)
                .Where(f => !f.FullName.Contains("\\publish\\", StringComparison.OrdinalIgnoreCase) && HasTestSeams(f.FullName))
                .OrderByDescending(f => f.LastWriteTimeUtc).FirstOrDefault()
            : null;
        return newest?.FullName ?? throw new E2EException($"No built app under {bin}. Build it first: windows\\build.ps1 build");
    }

    /// <summary>
    /// Whether the app at this path was built with its test seams (a release build is not): read from the assembly's
    /// <c>SETestSeams</c> metadata, without loading or running it.
    /// </summary>
    public static bool HasTestSeams(string exePath)
    {
        var dll = Path.ChangeExtension(exePath, ".dll");
        if (!File.Exists(dll)) return false;
        using var stream = File.OpenRead(dll);
        using var pe = new PEReader(stream);
        var metadata = pe.GetMetadataReader();
        foreach (var handle in metadata.GetAssemblyDefinition().GetCustomAttributes())
        {
            // an attribute's value: a two-byte prologue, then its string arguments
            var value = metadata.GetBlobReader(metadata.GetCustomAttribute(handle).Value);
            if (value.Length < 4 || value.ReadUInt16() != 1) continue;
            try
            {
                if (value.ReadSerializedString() == "SETestSeams")
                    return string.Equals(value.ReadSerializedString(), "true", StringComparison.OrdinalIgnoreCase);
            }
            catch (BadImageFormatException) { } // another attribute, with other arguments
        }
        return false;
    }
}
