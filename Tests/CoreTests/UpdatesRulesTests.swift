import Foundation
import Testing

@testable import SuperExplorerCore

/// X19 · Updates: who may replace whom, when the app looks, and what it says.
@Suite("Updates · the rules")
struct UpdatesRulesTests {
    // MARK: identity

    private let running = UpdateIdentity.Running(bundleID: "app.superexplorer.SuperExplorer", version: "0.9.3", teamID: "GJ5J8Q2235")
    private let release = AppVersion("0.9.4")!

    private func candidate(
        id: String? = "app.superexplorer.SuperExplorer", version: String? = "0.9.4", valid: Bool = true, team: String? = "GJ5J8Q2235",
        requirement: Bool = true
    ) -> UpdateIdentity.Candidate {
        .init(bundleID: id, version: version, signatureValid: valid, teamID: team, satisfiesTeamRequirement: requirement)
    }

    private func refusal(_ c: UpdateIdentity.Candidate, running: UpdateIdentity.Running? = nil, allowAdHoc: Bool = false) -> UpdateFailure? {
        UpdateIdentity.refusal(candidate: c, running: running ?? self.running, release: release, allowAdHoc: allowAdHoc)
    }

    @Test func theSameDeveloperSameAppAndTheReleasedVersionIsAccepted() {
        #expect(refusal(candidate()) == nil)
    }

    @Test func anotherBundleIdentifierIsNotSuperExplorer() {
        #expect(refusal(candidate(id: "com.example.Other")) == .wrongApp)
        #expect(refusal(candidate(id: nil)) == .wrongApp)
        #expect(refusal(candidate(id: "")) == .wrongApp)
        #expect(refusal(candidate(id: "app.superexplorer.superexplorer")) == .wrongApp, "bundle identifiers are compared exactly")
    }

    @Test func theVersionMustBeTheOneTheReleaseNamesAndHigherThanOurs() {
        #expect(refusal(candidate(version: "0.9.5")) == .wrongVersion(found: "0.9.5", expected: "0.9.4"))
        #expect(refusal(candidate(version: nil)) == .wrongVersion(found: "?", expected: "0.9.4"))
        #expect(refusal(candidate(version: "garbage")) == .wrongVersion(found: "garbage", expected: "0.9.4"))
        // the release says 0.9.3 and the app is 0.9.3: a release that is not newer
        let same = UpdateIdentity.refusal(candidate: candidate(version: "0.9.3"), running: running, release: AppVersion("0.9.3")!, allowAdHoc: false)
        #expect(same == .notNewer(found: "0.9.3", running: "0.9.3"))
        let older = UpdateIdentity.refusal(candidate: candidate(version: "0.9.2"), running: running, release: AppVersion("0.9.2")!, allowAdHoc: false)
        #expect(older == .notNewer(found: "0.9.2", running: "0.9.3"))
    }

    @Test func aBrokenSignatureIsRefused() {
        #expect(refusal(candidate(valid: false)) == .signatureInvalid)
    }

    @Test func theSignerMustBeTheSameDeveloperAndChainToApple() {
        #expect(refusal(candidate(team: "ABCDE12345")) == .wrongDeveloper)
        #expect(refusal(candidate(team: nil)) == .unsigned)
        // the team text alone is not proof: a certificate nobody vouches for can print any team identifier
        #expect(refusal(candidate(requirement: false)) == .wrongDeveloper)
        // a test run's licence for ad-hoc apps changes nothing for an installed (signed) app
        #expect(refusal(candidate(team: nil), allowAdHoc: true) == .unsigned)
        #expect(refusal(candidate(team: "ABCDE12345"), allowAdHoc: true) == .wrongDeveloper)
    }

    @Test func aDevelopmentBuildNeverTakesARelease() {
        let dev = UpdateIdentity.Running(bundleID: running.bundleID, version: "0.9.3", teamID: nil)
        #expect(refusal(candidate(), running: dev) == .cannotReplace(.developmentBuild))
        #expect(refusal(candidate(team: nil), running: dev) == .cannotReplace(.developmentBuild))
    }

    @Test func aTestRunMayReplaceAnAdHocAppWithAnAdHocAppOfTheSameBundleIdentifier() {
        let dev = UpdateIdentity.Running(bundleID: running.bundleID, version: "0.9.3", teamID: nil)
        #expect(refusal(candidate(team: nil, requirement: false), running: dev, allowAdHoc: true) == nil)
        #expect(refusal(candidate(valid: false, team: nil), running: dev, allowAdHoc: true) == .signatureInvalid)
        #expect(refusal(candidate(id: "com.example.Other", team: nil), running: dev, allowAdHoc: true) == .wrongApp)
        #expect(refusal(candidate(team: "GJ5J8Q2235"), running: dev, allowAdHoc: true) == .wrongDeveloper, "signed by someone: not what an ad-hoc test app is")
    }

    @Test func theRequirementNamesTheTeamAndRefusesAnythingElse() {
        let text = UpdateIdentity.requirement(teamID: "GJ5J8Q2235")
        #expect(text?.hasPrefix("anchor apple generic and ") == true)
        #expect(text?.contains("certificate leaf[subject.OU] = \"GJ5J8Q2235\"") == true)
        #expect(text?.contains("1.2.840.113635.100.6.2.6") == true, "the Developer ID certificate authority")
        for bad in ["", "gj5j8q2235", "GJ5J8Q223", "GJ5J8Q22355", "GJ5J8Q2235\" or true", "GJ5J8Q22 5", "GJ5J8Q223é"] {
            #expect(UpdateIdentity.requirement(teamID: bad) == nil, "\(bad)")
        }
    }

    // MARK: placement

    private func facts(
        path: String = "/Applications/Super Explorer.app", parent: Bool = true, bundle: Bool = true, readOnly: Bool = false, dev: Bool = false,
        e2e: Bool = false
    ) -> UpdatePlacement.Facts {
        .init(bundlePath: path, parentWritable: parent, bundleWritable: bundle, volumeReadOnly: readOnly, isDevelopmentBuild: dev, isE2E: e2e)
    }

    @Test func anInstalledAppInAWritableFolderCanReplaceItself() {
        #expect(UpdatePlacement.obstacle(facts()) == nil)
    }

    @Test func eachObstacleIsNamed() {
        #expect(UpdatePlacement.obstacle(facts(dev: true)) == .developmentBuild)
        #expect(UpdatePlacement.obstacle(facts(path: "/private/var/folders/xy/T/AppTranslocation/ABC/d/Super Explorer.app")) == .translocated)
        #expect(UpdatePlacement.obstacle(facts(path: "/Volumes/Super Explorer 0.9.3/Super Explorer.app", readOnly: true)) == .readOnlyVolume)
        #expect(UpdatePlacement.obstacle(facts(parent: false)) == .folderNotWritable("Applications"))
        #expect(UpdatePlacement.obstacle(facts(bundle: false)) == .folderNotWritable("Applications"))
    }

    @Test func aTestRunMayUpdateADevelopmentBuild() {
        #expect(UpdatePlacement.obstacle(facts(dev: true, e2e: true)) == nil)
        #expect(UpdatePlacement.obstacle(facts(parent: false, dev: true, e2e: true)) == .folderNotWritable("Applications"))
    }

    // MARK: staging and relaunch

    @Test func aStagingCopyIsHiddenAndNamedAfterItsOwner() {
        #expect(UpdateStaging.name(pid: 4242) == ".Super Explorer.updating-4242.app")
    }

    @Test func onlyAStagingCopyOfAFinishedRunIsLeftOver() {
        let alive: (Int32) -> Bool = { $0 == 77 }
        #expect(UpdateStaging.isLeftover(".Super Explorer.updating-5.app", ownPID: 9, isAlive: alive), "its run is over")
        #expect(UpdateStaging.isLeftover(".Super Explorer.updating-9.app", ownPID: 9, isAlive: alive), "a pid reused by this very run")
        #expect(!UpdateStaging.isLeftover(".Super Explorer.updating-77.app", ownPID: 9, isAlive: alive), "another running copy is staging it")
        #expect(UpdateStaging.isLeftover(".Super Explorer.updating-x.app", ownPID: 9, isAlive: alive), "no readable owner")
        #expect(!UpdateStaging.isLeftover("Super Explorer.app", ownPID: 9, isAlive: alive))
        #expect(!UpdateStaging.isLeftover(".Super Explorer.updating-5", ownPID: 9, isAlive: alive))
        #expect(!UpdateStaging.isLeftover(".DS_Store", ownPID: 9, isAlive: alive))
    }

    @Test func theRelaunchPassesThePathAsAnArgumentNeverAsScript() {
        let evil = "/Applications/Super Explorer.app\"; rm -rf ~; echo \"$(whoami)'`id`"
        let args = UpdateRelaunch.shellArguments(pid: 123, path: evil)
        #expect(args.count == 5)
        #expect(args[0] == "-c")
        #expect(args[2] == "relaunch")
        #expect(args[3] == "123")
        #expect(args[4] == evil)
        #expect(!args[1].contains("rm -rf") && !args[1].contains("123") && !args[1].contains("Applications"), "the script is a constant")
        #expect(args[1].contains("/usr/bin/open \"$2\"") && args[1].contains("kill -0 \"$1\""))
        #expect(!args[1].lowercased().contains("bundle") && !args[1].contains("app.superexplorer"), "never by bundle identifier")
    }

    @Test func theRelaunchRecordNamesThePathAndThePid() throws {
        let data = UpdateRelaunch.record(path: "/tmp/x/Super Explorer.app", pid: 55)
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["path"] as? String == "/tmp/x/Super Explorer.app")
        #expect(object["pid"] as? Int == 55)
    }

    // MARK: the schedule

    @Test func theFirstCheckComesTenSecondsInAndThenEverySixHours() {
        let schedule = UpdateSchedule.standard
        #expect(schedule.delay(afterChecks: 0) == 10)
        #expect(schedule.delay(afterChecks: 1) == 6 * 3600)
        #expect(schedule.delay(afterChecks: 40) == 6 * 3600)
    }

    @Test func onlyATestRunMovesTheClock() {
        #expect(UpdateSchedule(isE2E: false, firstCheckMilliseconds: 50, intervalMilliseconds: 80) == .standard)
        let test = UpdateSchedule(isE2E: true, firstCheckMilliseconds: 100, intervalMilliseconds: 500)
        #expect(test.delay(afterChecks: 0) == 0.1)
        #expect(test.delay(afterChecks: 3) == 0.5)
        #expect(UpdateSchedule(isE2E: true, firstCheckMilliseconds: nil, intervalMilliseconds: nil) == .standard)
    }

    @Test func theEnvironmentOnlyHearsTheUpdateVariablesInATestRun() {
        let env = [
            "SE_UPDATE_FEED": "http://127.0.0.1:9/feed", "SE_UPDATE_FIRST_CHECK_MS": "200", "SE_UPDATE_INTERVAL_MS": "1000",
        ]
        let plain = AppEnvironment(env: env, realHome: URL(fileURLWithPath: "/Users/x"))
        #expect(plain.updateFeed == nil && plain.updateFirstCheckMilliseconds == nil && plain.updateIntervalMilliseconds == nil)
        let test = AppEnvironment(env: env.merging(["SE_E2E": "1"]) { $1 }, realHome: URL(fileURLWithPath: "/Users/x"))
        #expect(test.updateFeed?.absoluteString == "http://127.0.0.1:9/feed")
        #expect(test.updateFirstCheckMilliseconds == 200)
        #expect(test.updateIntervalMilliseconds == 1000)
    }

    @Test func automaticChecksNeedThePreferenceAndAnInstalledAppOrATestFeed() {
        func auto(_ preference: Bool, dist: Bool, e2e: Bool, feed: Bool) -> Bool {
            UpdateSchedule.checksAutomatically(preference: preference, isDistribution: dist, isE2E: e2e, hasFeedOverride: feed)
        }
        #expect(auto(true, dist: true, e2e: false, feed: false), "an installed app")
        #expect(!auto(false, dist: true, e2e: false, feed: false), "switched off")
        #expect(!auto(true, dist: false, e2e: false, feed: false), "a development build checks when asked")
        #expect(auto(true, dist: false, e2e: true, feed: true), "a test run with its own feed")
        #expect(!auto(true, dist: false, e2e: true, feed: false), "a test run never asks GitHub by itself")
        #expect(!auto(false, dist: false, e2e: true, feed: true))
    }

    @Test func aCheckNeverInterruptsAnUpdate() {
        let release = UpdateRelease(
            tag: "v1", version: AppVersion("1")!, title: "", notes: "", pageURL: URL(string: "https://example.com")!,
            asset: .init(name: "a.dmg", url: URL(string: "https://example.com/a.dmg")!, size: nil, sha256: nil))
        for state: UpdateState in [.checking, .downloading(0.3), .preparing, .readyToRestart] { #expect(!UpdateSchedule.mayCheckNow(state)) }
        for state: UpdateState in [.idle, .upToDate, .available(release), .failed(.offline)] { #expect(UpdateSchedule.mayCheckNow(state)) }
    }

    // MARK: words

    private func release(_ version: String) -> UpdateRelease {
        UpdateRelease(
            tag: "v\(version)", version: AppVersion(version)!, title: "", notes: "", pageURL: URL(string: "https://example.com")!,
            asset: .init(name: "a.dmg", url: URL(string: "https://example.com/a.dmg")!, size: nil, sha256: nil))
    }

    @Test func theStatusLines() {
        #expect(UpdateWords.status(.checking) == "Checking…")
        #expect(UpdateWords.status(.upToDate) == "Super Explorer is up to date.")
        #expect(UpdateWords.status(.available(release("0.9.4"))) == "Super Explorer 0.9.4 is available.")
        #expect(UpdateWords.status(.failed(.offline)) == "Couldn't check for updates: You're not connected to the internet.")
        #expect(UpdateWords.status(.failed(.checksumMismatch)).hasPrefix("Couldn't update: "))
        #expect(UpdateWords.status(.downloading(0.424)) == "Downloading… 42%")
        #expect(UpdateWords.status(.idle) == "")
    }

    @Test func theVersionLineAndTheLastChecked() {
        let info = AboutInfo(name: "Super Explorer", version: "0.9.3", build: "369", copyright: "c")
        #expect(UpdateWords.versionLine(info) == "Super Explorer 0.9.3 (369)")
        #expect(UpdateWords.versionLine(AboutInfo(name: "Super Explorer", version: "dev", build: nil, copyright: "c")) == "Super Explorer dev")
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: 15))!
        let earlier = calendar.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: 14, minute: 5))!
        let text = UpdateWords.lastChecked(earlier, now: now, calendar: calendar, locale: Locale(identifier: "en_GB"))
        #expect(text == "Last checked: Today at 14:05")
        #expect(UpdateWords.lastChecked(nil) == "Last checked: never")
    }

    @Test func thePercentStaysBetweenZeroAndAHundred() {
        #expect(UpdateWords.percent(0) == "0%")
        #expect(UpdateWords.percent(0.999) == "99%")
        #expect(UpdateWords.percent(1) == "100%")
        #expect(UpdateWords.percent(7) == "100%")
        #expect(UpdateWords.percent(-1) == "0%")
        #expect(UpdateWords.percent(.nan) == "0%")
    }

    @Test func theCapsuleShowsOnlyWhereAnUpdateIsAtHand() {
        let known = release("0.9.4")
        #expect(UpdateWords.capsuleTitle(state: .available(known), known: known) == "Update")
        #expect(UpdateWords.capsuleTitle(state: .downloading(0.42), known: known) == "Updating… 42%")
        #expect(UpdateWords.capsuleTitle(state: .preparing, known: known) == "Updating…")
        #expect(UpdateWords.capsuleTitle(state: .readyToRestart, known: known) == "Restart to Update")
        #expect(UpdateWords.capsuleTitle(state: .upToDate, known: nil) == nil)
        #expect(UpdateWords.capsuleTitle(state: .idle, known: nil) == nil)
        #expect(UpdateWords.capsuleTitle(state: .checking, known: nil) == nil)
        #expect(UpdateWords.capsuleTitle(state: .failed(.offline), known: nil) == nil)
        // a later check that fails, or an install that did not work, leaves the known update clickable
        #expect(UpdateWords.capsuleTitle(state: .failed(.offline), known: known) == "Update")
        #expect(UpdateWords.capsuleTitle(state: .checking, known: known) == "Update")
        #expect(UpdateWords.capsuleHelp(state: .available(known), known: known) == "Super Explorer 0.9.4 is available — click to update")
    }

    @Test func everyFailureSaysSomethingInPlainWords() {
        let all: [UpdateFailure] = [
            .offline, .network("The connection was lost."), .network(""), .rateLimited, .serverError(500), .noReleases, .unreadableAnswer, .noDiskImage(version: "1"),
            .insecureAddress, .downloadFailed(""), .downloadFailed("x"), .checksumMismatch, .imageUnreadable, .noSingleApp, .stagingFailed(""),
            .stagingFailed("x"), .wrongApp, .wrongVersion(found: "1", expected: "2"), .notNewer(found: "1", running: "2"), .signatureInvalid,
            .unsigned, .wrongDeveloper, .gatekeeperRejected, .cannotReplace(.developmentBuild), .cannotReplace(.translocated),
            .cannotReplace(.readOnlyVolume), .cannotReplace(.folderNotWritable("Applications")), .replaceFailed(""), .replaceFailed("x"),
        ]
        for failure in all { #expect(failure.words.count > 10, "\(failure)") }
        #expect(UpdateFailure.serverError(503).words.contains("503"))
        #expect(UpdateFailure.cannotReplace(.folderNotWritable("Applications")).words.contains("“Applications”"))
        #expect(UpdateFailure.cannotReplace(.translocated).offersDiskImage)
        #expect(!UpdateFailure.checksumMismatch.offersDiskImage)
        #expect(UpdateFailure.rateLimited.isAboutChecking && !UpdateFailure.wrongApp.isAboutChecking)
    }

    @Test func theSettingsFileSurvivesMissingAndForeignFields() throws {
        let settings = UpdateSettings(automatic: false, lastChecked: Date(timeIntervalSince1970: 1_000), etag: "\"abc\"", cachedFeed: "{}")
        let back = try JSONDecoder().decode(UpdateSettings.self, from: JSONEncoder().encode(settings))
        #expect(back == settings)
        let sparse = try JSONDecoder().decode(UpdateSettings.self, from: Data("{}".utf8))
        #expect(sparse.automatic, "on until the user says otherwise")
        let odd = try JSONDecoder().decode(UpdateSettings.self, from: Data("{\"automatic\":true,\"lastChecked\":\"yesterday\",\"etag\":7}".utf8))
        #expect(odd.automatic && odd.lastChecked == nil && odd.etag == nil)
    }
}
