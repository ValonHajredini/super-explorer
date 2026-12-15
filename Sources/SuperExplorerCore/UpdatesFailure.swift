import Foundation

/// Why a check or an update did not work, in plain words (X19). Every case says what happened and, where there is something to do, what.
public enum UpdateFailure: Error, Equatable, Sendable {
    // checking
    /// No network: "You're not connected to the internet."
    case offline
    /// The server could not be reached or the answer broke off.
    case network(String)
    /// GitHub's rate limit (60 an hour without a sign-in) or an answer that says so.
    case rateLimited
    /// The server answered with an error status.
    case serverError(Int)
    /// There is no release yet (404).
    case noReleases
    /// The answer is not a release this app can read.
    case unreadableAnswer
    /// A newer release exists but carries no disk image (yet).
    case noDiskImage(version: String)
    /// The feed or the download is not on a secure address.
    case insecureAddress
    // downloading and checking what came
    case downloadFailed(String)
    case checksumMismatch
    case imageUnreadable
    case noSingleApp
    case stagingFailed(String)
    // who made it
    case wrongApp
    case wrongVersion(found: String, expected: String)
    case notNewer(found: String, running: String)
    case signatureInvalid
    case unsigned
    case wrongDeveloper
    case gatekeeperRejected
    // where it goes
    case cannotReplace(CannotReplace)
    case replaceFailed(String)

    /// Why this copy of the app cannot take the place of the running one.
    public enum CannotReplace: Equatable, Sendable {
        /// `make app` / `make run`: no developer signs it, so no release can be trusted to replace it.
        case developmentBuild
        /// Gatekeeper moved the app to a random read-only place until it is moved by the user (App Translocation).
        case translocated
        /// Running from a disk image or another read-only volume.
        case readOnlyVolume
        /// The folder the app is in (or the app itself) is not the user's to change.
        case folderNotWritable(String)
    }

    /// The reason in a sentence, to follow "Couldn't check for updates: " / "Couldn't update: " (or to be an alert's detail).
    public var words: String {
        switch self {
        case .offline: String(localized: "You're not connected to the internet.")
        case .network(let why): why.isEmpty ? String(localized: "The connection to GitHub failed.") : why
        case .rateLimited: String(localized: "GitHub is limiting requests right now. Try again in a little while.")
        case .serverError(let status): String(localized: "GitHub answered with an error (\(status)). Try again later.")
        case .noReleases: String(localized: "There is no release yet.")
        case .unreadableAnswer: String(localized: "GitHub's answer could not be read.")
        case .noDiskImage(let version): String(localized: "Super Explorer \(version) has no download yet. Try again in a little while.")
        case .insecureAddress: String(localized: "The update is not offered over a secure connection, so it was not used.")
        case .downloadFailed(let why): why.isEmpty ? String(localized: "The download failed.") : String(localized: "The download failed: \(why)")
        case .checksumMismatch: String(localized: "The download does not match the checksum GitHub published for it, so it was thrown away.")
        case .imageUnreadable: String(localized: "The downloaded disk image could not be opened.")
        case .noSingleApp: String(localized: "The disk image does not hold exactly one app.")
        case .stagingFailed(let why):
            why.isEmpty ? String(localized: "The new version could not be unpacked.") : String(localized: "The new version could not be unpacked: \(why)")
        case .wrongApp: String(localized: "The app in the download is not Super Explorer.")
        case .wrongVersion(let found, let expected):
            String(localized: "The app in the download is version \(found), not the \(expected) the release names.")
        case .notNewer(let found, let running):
            String(localized: "The app in the download (\(found)) is not newer than this one (\(running)).")
        case .signatureInvalid: String(localized: "The app in the download has a broken signature.")
        case .unsigned: String(localized: "The app in the download is not signed by a developer.")
        case .wrongDeveloper: String(localized: "The app in the download was not made by the same developer as this one.")
        case .gatekeeperRejected: String(localized: "macOS would not let the app in the download run, so it was not installed.")
        case .cannotReplace(let why):
            switch why {
            case .developmentBuild:
                String(localized: "This is a development build, which never replaces itself with a release.")
            case .translocated:
                String(localized: "macOS is running Super Explorer from a temporary place. Move it to Applications first, then update.")
            case .readOnlyVolume:
                String(localized: "Super Explorer is running from a disk image or a read-only disk. Drag it to Applications first, then update.")
            case .folderNotWritable(let folder):
                String(localized: "Super Explorer cannot replace itself in “\(folder)” because the folder is not yours to change.")
            }
        case .replaceFailed(let why):
            why.isEmpty ? String(localized: "The new version could not take the old one's place.") : String(localized: "The new version could not take the old one's place: \(why)")
        }
    }

    /// Where the app cannot replace itself, the alert offers to open the disk image so the user can do it by hand.
    public var offersDiskImage: Bool {
        if case .cannotReplace = self { return true }
        return false
    }

    /// Does the failure belong to looking for an update (as opposed to installing one)? Settings words the two differently.
    public var isAboutChecking: Bool {
        switch self {
        case .offline, .network, .rateLimited, .serverError, .noReleases, .unreadableAnswer, .noDiskImage: true
        default: false
        }
    }
}
