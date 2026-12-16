using System.IO.Pipes;
using System.Security.AccessControl;
using System.Security.Principal;

namespace SuperExplorer.E2EKit;

/// <summary>Who may do what with the driver's pipe: a security identifier and whether it is allowed or denied.</summary>
public sealed record PipeRule(string Sid, bool Allowed);

public sealed partial class SuperExplorerApp
{
    /// <summary>The access list of the driver's pipe, as the test's own end of it reads it.</summary>
    public IReadOnlyList<PipeRule> PipeAccessList() =>
        driver!.Pipe.GetAccessControl().GetAccessRules(true, true, typeof(SecurityIdentifier)).Cast<PipeAccessRule>()
            .Select(rule => new PipeRule(rule.IdentityReference.Value, rule.AccessControlType == AccessControlType.Allow))
            .ToList();

    public bool HasExited => process.HasExited;
    /// <summary>How it ended; only once <see cref="HasExited"/>.</summary>
    public int ExitCode => process.ExitCode;

    /// <summary>Waits for the app to end by itself; false when it is still running after <paramref name="timeout"/>.</summary>
    public async Task<bool> WaitForExitAsync(TimeSpan timeout)
    {
        using var limit = new CancellationTokenSource(timeout);
        try
        {
            await process.WaitForExitAsync(limit.Token);
            return true;
        }
        catch (OperationCanceledException) { return false; }
    }
}
