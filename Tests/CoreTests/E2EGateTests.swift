import Foundation
import Testing

@testable import SuperExplorerCore

/// The test driver lets whoever reaches its socket click, type and read file names, so the gate that starts it is pinned:
/// only `SE_E2E=1`, exactly, turns test mode on — a socket path, a parent PID or a watch delay alone never do.
@Suite("The e2e gate")
struct E2EGateTests {
    private let home = URL(fileURLWithPath: "/Users/someone")

    @Test func onlyTheExactValueOneTurnsTestModeOn() {
        #expect(AppEnvironment(env: ["SE_E2E": "1"], realHome: home).isE2E)
        for value in ["", "0", "true", "yes", "TRUE", " 1", "1 ", "11", "on"] {
            #expect(!AppEnvironment(env: ["SE_E2E": value], realHome: home).isE2E, "SE_E2E=\(value.debugDescription) must not start the driver")
        }
        #expect(!AppEnvironment(env: [:], realHome: home).isE2E)
    }

    @Test func theOtherTestVariablesDoNothingByThemselves() {
        let env = AppEnvironment(
            env: ["SE_E2E_SOCKET": "/private/tmp/x/driver.sock", "SE_E2E_PARENT_PID": "1234", "SE_WATCH_START_DELAY_MS": "1500"],
            realHome: home)
        #expect(!env.isE2E, "a socket path alone is not test mode: AppDelegate starts the driver only when isE2E is true")
        #expect(env.watchStartDelayMilliseconds == 0, "the watch delay is honoured only under SE_E2E=1")
    }
}
