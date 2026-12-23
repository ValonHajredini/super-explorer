namespace SuperExplorer.Shell.SuperDrop;

/// <summary>The hello's <c>os</c>: the Mac app sends "mac" or "win" (its SuperDropOS tokens); the rule book once said "windows". Both are read; inside the app a Windows computer is always "windows" and anything else is "computer".</summary>
public static class SuperDropPeerOs
{
    public static string Canonical(string? token) => token switch { "mac" => "mac", "win" or "windows" => "windows", _ => "computer" };
}
