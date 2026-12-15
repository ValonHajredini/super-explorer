namespace SuperExplorer.Core;

public enum FolderErrorKind { Denied, Gone, NotAFolder, NotReady, Unreachable, Other }

/// <summary>Why a folder cannot be shown, in plain words: the sentence a pane shows instead of a list. Never a crash, never a code alone.</summary>
public sealed record FolderError(FolderErrorKind Kind, string Message, string? Detail = null)
{
    // Win32 error codes (winerror.h)
    private const int FileNotFound = 2, PathNotFound = 3, AccessDenied = 5, NotReadyCode = 21, SharingViolation = 32,
        BadNetPath = 53, NetNameDeleted = 64, BadNetName = 67, Directory = 267, CantAccessFile = 1920,
        NetworkUnreachable = 1231, LogonFailure = 1326, NoMediaInDrive = 1112, DeviceNotConnected = 1167, SemaphoreTimeout = 121,
        UnexpectedNetworkError = 59, HostUnreachable = 1232, ConnectionUnavailable = 1201, BadPathName = 161;

    /// <summary>
    /// The sentence for a failed listing of <paramref name="path"/>. <paramref name="errorCode"/> (the Win32 error) decides;
    /// <paramref name="systemMessage"/> is shown small under the sentence only when we have no words of our own.
    /// </summary>
    public static FolderError Describe(string path, int errorCode, string? systemMessage = null)
    {
        var name = PathUtil.Name(path);
        return errorCode switch
        {
            AccessDenied or CantAccessFile or LogonFailure =>
                new(FolderErrorKind.Denied, $"You don’t have permission to open “{name}”."),
            FileNotFound or PathNotFound or BadPathName =>
                new(FolderErrorKind.Gone, $"“{name}” no longer exists."),
            Directory =>
                new(FolderErrorKind.NotAFolder, $"“{name}” is a file, not a folder."),
            NoMediaInDrive =>
                new(FolderErrorKind.NotReady, $"There’s no disk in “{name}”. Insert a card or disk and try again."),
            DeviceNotConnected =>
                new(FolderErrorKind.NotReady, $"“{name}” isn’t connected. Plug the device in and try again."),
            NotReadyCode =>
                new(FolderErrorKind.NotReady, $"“{name}” isn’t ready. Check that the drive is connected and has a disk in it."),
            BadNetPath or NetNameDeleted or BadNetName or NetworkUnreachable or SemaphoreTimeout or UnexpectedNetworkError
                or HostUnreachable or ConnectionUnavailable =>
                new(FolderErrorKind.Unreachable, $"Windows can’t reach “{name}”. Check the network connection."),
            SharingViolation =>
                new(FolderErrorKind.Other, $"“{name}” is in use by another program and can’t be opened right now."),
            _ => new(FolderErrorKind.Other, $"Super Explorer can’t open “{name}”.", string.IsNullOrWhiteSpace(systemMessage) ? null : systemMessage.Trim()),
        };
    }

    /// <summary>
    /// "Retry as administrator" helps only when Windows said no to this user (an elevated process may have the right). Never offered
    /// for a missing folder, a drive that is not ready or a share that is down; and never run by itself.
    /// </summary>
    public bool CanRetryAsAdministrator => Kind == FolderErrorKind.Denied;

    /// <summary>The folder is not there (any more): what "a folder that vanished" means to later stories.</summary>
    public bool IsGone => Kind is FolderErrorKind.Gone or FolderErrorKind.NotAFolder;
}
