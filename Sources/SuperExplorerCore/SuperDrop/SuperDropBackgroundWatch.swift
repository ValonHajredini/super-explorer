import Foundation

// NB15 (rule book §22): the login helper keeps Bluetooth watch while the app is closed, so the map is ready the moment the app opens.
// What is pure lives here: the one question "does the helper use the radio now?", the duty cycle (2 s of listening in every 30 s) and the
// hand-over order. Nothing here touches a radio, a file or a clock: the helper hands `now` in, and a test decides what time it is.

public enum SuperDropBackgroundWatch {
    /// The helper listens for this long, then sleeps until the next period (§22.2). **Why 2 s in 30 s:** the app's own advertisement changes
    /// every 15 minutes and each one is sent about once a second by every computer that is visible, so a 2 s window hears every computer
    /// within reach with near certainty (it needs one advertisement), and the radio listens for 6.7 % of the time — about a fifteenth of
    /// continuous scanning, which a laptop's Bluetooth and Wi-Fi (they share the 2.4 GHz antenna) would feel. 30 s keeps the cache at most
    /// one period behind the room, well inside the 60 s a computer counts as "here now" (§22.5). The numbers are measured on a real laptop
    /// only as a hand check; the e2e seam `SE_SUPERDROP_BT_DUTY_MS` shortens them for a test.
    public static let burstSeconds = 2.0
    public static let periodSeconds = 30.0
    /// A cached computer seen this recently is drawn at once; an older one is grey with "last seen" (the NB10 rule), or gone when nobody trusts it.
    public static let freshSeconds = 60.0

    /// The helper uses the radio only when **both** switches are on, the app is not running (it has its own radio then) and the Mac is awake.
    /// "Both" is the one-switch rule: NB3b's "Receive files when Super Explorer is closed" and NB13's Bluetooth switch (§22.1).
    public static func usesRadio(backgroundSwitch: Bool, bluetoothSwitch: Bool, appRunning: Bool, asleep: Bool) -> Bool {
        backgroundSwitch && bluetoothSwitch && !appRunning && !asleep
    }

    /// What the helper's radio is told to do at this moment.
    public struct Plan: Equatable, Sendable {
        /// Advertise the rotating token (NB9 decides whether: this is only "the radio may speak").
        public var advertise: Bool
        /// Scan now (inside a burst).
        public var listen: Bool
        /// When to ask again (seconds on the same clock as `now`): the end of the burst or the start of the next one.
        public var nextChange: Double
    }

    /// The duty cycle. `anchor` is where the first burst starts (the moment the helper took over the radio); the bursts then run `[anchor + k·period,
    /// anchor + k·period + burst)`. A visible map (the app is open) never reaches here: the app scans continuously itself.
    public struct DutyCycle: Equatable, Sendable {
        public var burst: Double
        public var period: Double
        public init(burst: Double = SuperDropBackgroundWatch.burstSeconds, period: Double = SuperDropBackgroundWatch.periodSeconds) {
            self.period = max(period, 0.001)
            self.burst = min(max(burst, 0.001), self.period)
        }

        /// The e2e seam `SE_SUPERDROP_BT_DUTY_MS="200:1000"` (burst : period, milliseconds). Anything else, and every build outside e2e, is the real numbers.
        public init(seam text: String?) {
            let parts = (text ?? "").split(separator: ":").compactMap { Double($0) }
            if parts.count == 2, parts[0] > 0, parts[1] >= parts[0], parts[1] <= 600_000 {
                self.init(burst: parts[0] / 1000, period: parts[1] / 1000)
            } else {
                self.init()
            }
        }

        /// Listen at `now`? Advertising is not part of the cycle (it is continuous while the radio is in use: a computer that listens in bursts only
        /// hears if the others are heard, and the other side's burst needs OUR advertisement to be there whenever it listens).
        public func plan(now: Double, anchor: Double) -> Plan {
            let into = max(0, now - anchor)
            let k = (into / period).rounded(.down)
            let phase = into - k * period
            if phase < burst { return Plan(advertise: true, listen: true, nextChange: anchor + k * period + burst) }
            return Plan(advertise: true, listen: false, nextChange: anchor + (k + 1) * period)
        }

        /// Share of the time the radio listens, for the numbers in the report.
        public var share: Double { burst / period }
    }

    /// The hand-over order (§22.6). The helper going quiet: radio first, then lock. The app starting: wait for the helper's lock (≤ 3 s).
    public enum Step: String, Equatable, Sendable {
        case stopAdvertising, stopScanning, releaseLock
    }

    public static let goingQuiet: [Step] = [.stopAdvertising, .stopScanning, .releaseLock]
}
