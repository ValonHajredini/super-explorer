import Foundation
import Testing

@testable import SuperExplorerCore

/// R2 · Ship it: what the About panel says and the rule that an installed app never runs test code.
@Suite("Release builds")
struct ReleaseBuildTests {
    private let home = URL(fileURLWithPath: "/Users/someone")

    // MARK: the About panel's words

    @Test func aboutReadsTheBundle() {
        let about = AboutInfo(info: [
            "CFBundleDisplayName": "Super Explorer", "CFBundleName": "SuperExplorer", "CFBundleShortVersionString": "0.1.0",
            "CFBundleVersion": "212", "NSHumanReadableCopyright": "Copyright © 2026 Super Explorer",
        ])
        #expect(about.name == "Super Explorer")
        #expect(about.versionLine == "Version 0.1.0 (212)")
        #expect(about.copyright == "Copyright © 2026 Super Explorer")
        #expect(about.credits == "A file explorer for macOS — Finder's calm, Explorer's power.")
    }

    @Test func aboutHasAnAnswerOutsideABundle() {
        // `swift run` has no Info.plist: the panel still has a name and a version
        let about = AboutInfo(info: nil)
        #expect(about.name == "Super Explorer")
        #expect(about.versionLine == "Version dev")
        #expect(!about.copyright.isEmpty)
        // blank values count as missing, and a build number equal to the version is not printed twice
        #expect(AboutInfo(info: ["CFBundleShortVersionString": "  ", "CFBundleVersion": ""]).versionLine == "Version dev")
        #expect(AboutInfo(info: ["CFBundleShortVersionString": "2", "CFBundleVersion": "2"]).versionLine == "Version 2")
    }

    // MARK: an installed app never runs test code

    @Test func onlyTheStampedKeyMakesADistributionBuild() {
        #expect(DistributionBuild.isDistribution(info: ["SEDistributionBuild": true]))
        #expect(!DistributionBuild.isDistribution(info: nil))
        #expect(!DistributionBuild.isDistribution(info: [:]))
        #expect(!DistributionBuild.isDistribution(info: ["SEDistributionBuild": false]))
        // a string is not the stamp (PlistBuddy writes a real <true/>)
        #expect(!DistributionBuild.isDistribution(info: ["SEDistributionBuild": "true"]))
    }

    @Test func aDistributionBuildDropsEverySEVariable() {
        let env = [
            "SE_E2E": "1", "SE_E2E_SOCKET": "/private/tmp/x/driver.sock", "SE_TRASH_DIR": "/tmp/t", "SE_PASTEBOARD": "p", "SE_VOLUMES_DIR": "/tmp/v",
            "SE_SPOTLIGHT_ROOT": "/tmp/s", "SE_START_PATH": "/tmp", "SE_HOME": "/tmp/h", "SE_USER_DATA": "/tmp/u", "SE_WATCH_START_DELAY_MS": "9",
            "PATH": "/usr/bin", "HOME": "/Users/someone", "SEE_NOTHING": "x", "se_e2e": "1",
        ]
        let dropped = DistributionBuild.variablesToDrop(in: env)
        #expect(dropped.allSatisfy { $0.hasPrefix("SE_") })
        #expect(dropped.count == 10)
        #expect(Set(dropped).isSuperset(of: ["SE_E2E", "SE_E2E_SOCKET", "SE_TRASH_DIR", "SE_PASTEBOARD", "SE_VOLUMES_DIR", "SE_SPOTLIGHT_ROOT"]))
        // the system's own variables are none of our business
        #expect(!dropped.contains("PATH") && !dropped.contains("HOME") && !dropped.contains("SEE_NOTHING") && !dropped.contains("se_e2e"))
    }

    @Test func scrubbingTheProcessEnvironmentTurnsTestModeOff() {
        setenv("SE_E2E", "1", 1)
        setenv("SE_R2_PROBE", "x", 1)
        defer {
            unsetenv("SE_E2E")
            unsetenv("SE_R2_PROBE")
        }
        // only the two names this test made are handed over, so a test runner started with SE_APP_PATH keeps its own
        let mine = ["SE_E2E": "1", "SE_R2_PROBE": "x"]
        // a plain build keeps them: the e2e suite depends on it
        #expect(DistributionBuild.scrubEnvironment(info: ["CFBundleName": "x"], env: mine).isEmpty)
        #expect(AppEnvironment(env: ProcessInfo.processInfo.environment, realHome: home).isE2E)
        // the installed app drops them before AppEnvironment (or anything else) reads the environment
        let dropped = DistributionBuild.scrubEnvironment(info: ["SEDistributionBuild": true], env: mine)
        #expect(dropped.contains("SE_E2E") && dropped.contains("SE_R2_PROBE"))
        #expect(ProcessInfo.processInfo.environment["SE_E2E"] == nil)
        #expect(!AppEnvironment(env: ProcessInfo.processInfo.environment, realHome: home).isE2E)
    }
}
