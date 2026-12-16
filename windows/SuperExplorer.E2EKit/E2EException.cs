namespace SuperExplorer.E2EKit;

/// <summary>A test could not do what it asked of the app; the message says what was waited for and what was there instead.</summary>
public sealed class E2EException(string message) : Exception(message);
