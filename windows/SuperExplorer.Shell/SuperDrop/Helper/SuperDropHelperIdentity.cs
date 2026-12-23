using SuperExplorer.Core.SuperDrop;

namespace SuperExplorer.Shell.SuperDrop.Helper;

/// <summary>
/// The helper's way to this PC's identity (w_56 · brief 7): it opens the key the app made, on the same hardware, and nothing else. It never makes a key, never sets one
/// aside, never writes: a PC that never opened Super Drop, a clone and a key that cannot be read all leave the helper with nothing to announce.
/// </summary>
public static class SuperDropHelperIdentity
{
    public enum Why { None, NoKey, Clone, Unreadable }

    public static (SuperDropIdentity? Identity, Why Problem) Load(ISuperDropKeyStore store, ISuperDropHardwareIdentity hardware)
    {
        SuperDropKeyStoreState state;
        try { state = store.Inspect(); }
        catch (SuperDropKeyStoreException) { return (null, Why.Unreadable); }
        if (!state.Exists) return (null, Why.NoKey);
        var verdict = SuperDropCloneRule.DecideIdentity(state.Exists, state.Readable, state.Hardware, hardware.Read());
        return verdict switch
        {
            SuperDropCloneRule.Verdict.Keep when state.Identity is { } stored => (SuperDropIdentity.FromScalar(stored.PrivateKey), Why.None),
            SuperDropCloneRule.Verdict.Off => (null, Why.Unreadable),
            _ => (null, Why.Clone), // the app makes a new key for a clone at its next start; the helper waits for that
        };
    }

    public static string Sentence(Why why) => why switch
    {
        Why.NoKey => "Open Super Explorer once to set up Super Drop.",
        Why.Clone => "Open Super Explorer once: this PC needs a new Super Drop identity.",
        Why.Unreadable => "Super Drop can’t open this PC’s identity. Open Super Explorer to repair it.",
        _ => "",
    };
}
