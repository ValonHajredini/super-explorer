import Foundation

/// An app built to be installed (`make release` / `make dmg`) carries `SEDistributionBuild = true` in its Info.plist
/// (`scripts/stamp-version.sh --distribution`). Such an app never runs test code: the first thing `main.swift` does is
/// drop every `SE_*` variable from its environment, so `SE_E2E=1` (which starts the test driver), `SE_TRASH_DIR`,
/// `SE_PASTEBOARD`, `SE_VOLUMES_DIR` … can not switch a test seam on, wherever the variable came from (a shell profile,
/// `launchctl setenv`, a launcher). The seams stay gated on `SE_E2E=1` for everything else, so `CONFIG=release make e2e`
/// (a release build that is NOT a distribution build) still works.
public enum DistributionBuild {
    /// The Info.plist key `scripts/stamp-version.sh --distribution` adds.
    public static let infoKey = "SEDistributionBuild"

    /// Every variable Super Explorer reads starts with this.
    public static let variablePrefix = "SE_"

    /// Is this bundle's Info.plist the one of an installed (distribution) build?
    public static func isDistribution(info: [String: Any]?) -> Bool {
        (info?[infoKey] as? Bool) == true
    }

    /// The names a distribution build drops from `env` — all of the `SE_*` ones, sorted.
    public static func variablesToDrop(in env: [String: String]) -> [String] {
        env.keys.filter { $0.hasPrefix(variablePrefix) }.sorted()
    }

    /// Remove the `SE_*` variables from this process when `info` says it is a distribution build, **or** its executable is
    /// signed by a developer: started through a link or a copy outside its bundle it has no Info.plist to say so (H4), and the
    /// signature travels with it. Must run before anything reads the environment (it is the first statement of `main.swift`).
    /// Returns the names it dropped (empty for any other build). The signature is only read when there is something to drop.
    @discardableResult
    public static func scrubEnvironment(
        info: [String: Any]?, env: [String: String] = ProcessInfo.processInfo.environment,
        teamSigned: () -> Bool = { AppTrust.ownTeamID() != nil }
    ) -> [String] {
        let names = variablesToDrop(in: env)
        guard !names.isEmpty, isDistribution(info: info) || teamSigned() else { return [] }
        for name in names { unsetenv(name) }
        return names
    }
}
