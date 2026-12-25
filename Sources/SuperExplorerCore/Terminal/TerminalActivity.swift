import Foundation

/// What a terminal is doing, as the footer's setup chip shows it (TM6).
///
/// - `working`: something works — a plain command that shows it (a build), or a program that says so. The chip spins.
/// - `waiting`: a program has stopped to ask the user something (a question, a permission). The chip is yellow.
/// - `finished`: work ended while nobody was looking at the tab. The chip is green until the tab is in front.
/// - `idle`: nothing of that — a shell at its prompt, a program that sits at its own prompt (an agent with nothing to do, `vim`,
///   a pager), or a command that waits (a dev server with nothing to serve, `tail -f`). Such a program still "runs" for the question
///   before closing (`TerminalSession.runningCommand`); it is not busy.
public enum TerminalActivity: String, Sendable, Codable, CaseIterable {
    case idle, finished, working, waiting

    /// Which one a chip shows when its shells differ: a question beats work, work beats what already ended.
    var rank: Int {
        switch self {
        case .idle: 0
        case .finished: 1
        case .working: 2
        case .waiting: 3
        }
    }

    public static func combined(_ all: some Sequence<TerminalActivity>) -> TerminalActivity {
        all.max { $0.rank < $1.rank } ?? .idle
    }
}

/// What a program says about itself through OSC 7501 — the status reports Claude Code sends to a terminal that answers its query
/// (measured on Claude Code 2.1.352: it asks `OSC 7501 ; ?` at start, and to a terminal that echoes the query back it then reports
/// `state=idle:app=claude-code`, `state=working[:msg=…]`, `state=blocked:kind=question|permission:msg=…`, `state=done`, and
/// `state=clear` when it leaves; `msg` is base64).
public struct AgentReport: Equatable, Sendable {
    public enum State: String, Sendable {
        /// At its own prompt, nothing asked of it yet (or the user interrupted it).
        case idle
        case working
        /// Stopped to ask the user: `kind` says what ("question", "permission").
        case blocked
        /// The work it was asked for is over.
        case done
        /// It is leaving: forget what it said.
        case clear
    }

    public var state: State
    public var app: String
    public var kind: String
    /// What it is doing or asking, in its own words — text from a program, so plain, short and without control characters.
    public var message: String

    public init(state: State, app: String = "", kind: String = "", message: String = "") {
        self.state = state
        self.app = app
        self.kind = kind
        self.message = message
    }
}

public enum AgentStatus {
    public static let osc = 7501
    /// A longer report is not read at all (a program's output is not to be trusted with our memory).
    public static let maximumPayload = 4096
    public static let maximumMessage = 160

    public enum Message: Equatable, Sendable {
        /// "Do you understand these reports?"
        case query
        case report(AgentReport)
    }

    /// The answer to the query: the query itself, back (`ESC ] 7501 ; ? ESC \`). A fixed text — nothing of the program's is echoed.
    public static let reply: [UInt8] = [0x1B, 0x5D] + Array("\(osc);?".utf8) + [0x1B, 0x5C]

    /// The payload after `7501;`. `nil` = not one of ours (unknown state, too long, no state at all): ignored.
    public static func parse(_ payload: some Collection<UInt8>) -> Message? {
        guard payload.count <= maximumPayload, !payload.isEmpty else { return nil }
        let text = String(decoding: payload, as: UTF8.self)
        if text == "?" { return .query }
        var fields: [String: String] = [:]
        for field in text.split(separator: ":", omittingEmptySubsequences: true) {
            guard let equals = field.firstIndex(of: "=") else { continue }
            let key = String(field[..<equals])
            if fields[key] == nil { fields[key] = String(field[field.index(after: equals)...]) }
        }
        guard let state = fields["state"].flatMap(AgentReport.State.init(rawValue:)) else { return nil }
        return .report(
            AgentReport(
                state: state, app: word(fields["app"]), kind: word(fields["kind"]), message: readable(fields["msg"])))
    }

    /// A name such as "claude-code" or "permission": letters, digits, `-` `_` `.`, at most 40 of them.
    static func word(_ value: String?) -> String {
        guard let value else { return "" }
        let allowed = value.unicodeScalars.prefix(40).filter {
            ($0.isASCII && ($0.properties.isAlphabetic || ("0"..."9").contains($0))) || $0 == "-" || $0 == "_" || $0 == "."
        }
        return String(String.UnicodeScalarView(allowed))
    }

    /// The base64 message as one plain line: no control characters, white space collapsed, cut at `maximumMessage`.
    static func readable(_ base64: String?) -> String {
        guard let base64, base64.utf8.count <= maximumPayload, let data = Data(base64Encoded: base64) else { return "" }
        let text = String(decoding: data, as: UTF8.self)
        var line = ""
        var pendingSpace = false
        var count = 0
        for scalar in text.unicodeScalars {
            let category = scalar.properties.generalCategory
            if scalar.properties.isWhitespace || category == .control || category == .format || category == .lineSeparator
                || category == .paragraphSeparator
            {
                pendingSpace = !line.isEmpty
                continue
            }
            if category == .unassigned || category == .privateUse || category == .surrogate || scalar == "\u{FFFD}" { continue }
            if pendingSpace {
                line.append(" ")
                pendingSpace = false
            }
            line.unicodeScalars.append(scalar)
            count += 1
            if count >= maximumMessage {
                line.append("…")
                break
            }
        }
        return line
    }
}

/// One shell's activity, worked out from what is known about it — pure, with the time handed in (seconds on any steady clock).
///
/// Who says what a shell does, most trusted first:
/// 1. **The program itself** (`reported`, OSC 7501): working / blocked / done / idle. Nothing else is asked while it speaks.
/// 2. **Its window title** (`titled`): Claude Code without the reports puts "✳" before the title while it rests and a turning
///    "◐ ◑" while it works. It cannot say "blocked", so the end of work counts as finished.
/// 3. **What runs** (`observe(job:)`): a command that left the terminal as the shell set it up (`.command`: a build, a server) is
///    working while it shows it: it has just begun, it keeps printing, or it uses the processor. Once it has done none of that for a
///    while it rests (X28: a dev server that waits for requests used to spin for days), and a line now and then — a request in a
///    server's log — does not make it work again. A program that took the keyboard for itself (`.interactive`: an editor, a pager,
///    `ssh`, an agent that reports nothing) is working only while it keeps printing on its own for a while — never for an echo of
///    what the user types, nor for one redraw.
///
/// **Finished** is remembered as a moment (`doneAt`) and shown until the tab is looked at after it (`seen`).
public struct ShellActivity: Equatable, Sendable {
    /// What has the terminal, as the system says.
    public enum Job: Equatable, Sendable {
        /// The shell, at its prompt.
        case none
        /// A command, with the terminal as the shell hands it over (whole lines): nobody types into it key by key.
        case command
        /// A program that reads its own keys (raw mode).
        case interactive
    }

    public struct Timing: Equatable, Sendable {
        /// Output this soon after a key is the key's echo, not the program working.
        public var echo: Double = 0.4
        /// A pause this long ends a stretch of output.
        public var gap: Double = 1.0
        /// A program that takes keys counts as working once it has printed on its own for this long…
        public var sustain: Double = 1.5
        /// …and as done once it has been quiet for this long.
        public var quiet: Double = 1.5
        /// A command shorter than this never leaves a "finished" behind (the shell's own housekeeping, a `cd`).
        public var minimumCommand: Double = 1.0
        /// A plain command that has shown no work for this long rests.
        public var rest: Double = 10
        /// A pause this long ends a plain command's stretch of output (a progress line that comes once a second is one stretch).
        public var commandGap: Double = 1.5
        /// A plain command that uses this share of one processor core works, whether it prints or not. Far above an idle dev server
        /// (`ng serve` was measured at 0.1 – 0.2 %, `php artisan serve` at 0), far below a compiler (a whole core or more).
        public var busyShare: Double = 0.15

        public init() {}
    }

    /// The processor time everything in one process group has used so far, its ended children included.
    public struct ProcessorTime: Equatable, Sendable {
        public var group: Int32
        public var seconds: Double

        public init(group: Int32, seconds: Double) {
            self.group = group
            self.seconds = seconds
        }
    }

    public var timing = Timing()

    private var agent: AgentReport.State?
    public private(set) var agentApp = ""
    public private(set) var agentKind = ""
    public private(set) var agentMessage = ""
    /// The title's glyph: true = working, false = resting, nil = the title says nothing.
    private var titleWorks: Bool?
    private var job: Job = .none
    private var jobStart: Double?
    private var burstStart: Double?
    private var lastOutput: Double?
    private var lastInput: Double?
    /// The program printed long enough to count as working, and that stretch has not been closed yet.
    private var flowed = false
    /// When a plain command last showed that it works: it began, printed for a while, or used the processor.
    private var lastWork: Double?
    /// What the command's processes had used when that was last compared, and when.
    private var processor: Sample?
    private struct Sample: Equatable, Sendable {
        var time: ProcessorTime
        var at: Double
    }
    private var doneAt: Double?
    private var seenAt: Double?

    public init() {}

    /// The state the program last reported ("working", "blocked"…), "" when it reports nothing (the test driver).
    public var reportedState: String { agent?.rawValue ?? "" }

    // MARK: what happened

    public mutating func reported(_ report: AgentReport, now: Double) {
        resetFlow()
        titleWorks = nil
        guard report.state != .clear else {
            agent = nil
            agentApp = ""
            agentKind = ""
            agentMessage = ""
            return
        }
        agent = report.state
        agentApp = report.app
        agentKind = report.state == .blocked ? report.kind : ""
        agentMessage = report.state == .blocked || report.state == .working ? report.message : ""
        if report.state == .done { doneAt = now }
    }

    /// The program set the window's title.
    public mutating func titled(_ title: String, now: Double) {
        guard agent == nil else { return }
        let says = Self.titleGlyph(title)
        if titleWorks == true, says == false { doneAt = now }
        if says != nil { resetFlow() }
        titleWorks = says
    }

    /// "✳ …" rests, "◐ …" (any of the turning circles, or a braille spinner cell) works; anything else says nothing.
    static func titleGlyph(_ title: String) -> Bool? {
        guard let first = title.unicodeScalars.first else { return nil }
        if first == "\u{2733}" { return false }
        if ("\u{25D0}"..."\u{25D3}").contains(first) || ("\u{2801}"..."\u{28FF}").contains(first) { return true }
        return nil
    }

    /// The program printed something.
    public mutating func output(now: Double) {
        guard agent == nil, titleWorks == nil else { return }
        if let lastInput, now - lastInput < timing.echo { return }
        if let lastOutput, now - lastOutput <= (job == .command ? timing.commandGap : timing.gap), burstStart != nil {
            self.lastOutput = now
        } else {
            burstStart = now
            lastOutput = now
        }
        if let burstStart, now - burstStart >= timing.sustain { flowed = true }
    }

    /// Something was sent to the program: a key, a paste — or the screen's own answer to a question of the program, which is why
    /// this says nothing about anybody looking. Output right after it is its echo.
    public mutating func typed(now: Double) { lastInput = now }

    /// The tab is in front of the user now.
    public mutating func seen(now: Double) { seenAt = now }

    /// What has the terminal now, and — for a plain command — what its processes have used of the processor. Called whenever somebody
    /// looks (`activity` is read right after), so the changes are found here: a command that ended, a program that stopped printing.
    public mutating func observe(job newJob: Job, processor time: ProcessorTime? = nil, now: Double) {
        if newJob != .none, job == .none {
            jobStart = now
        } else if newJob == .none, job != .none {
            // the shell has the terminal back: whatever the program said about itself is over. It leaves a "finished" behind when
            // it ended in the middle of work, or was a plain command — not a program that was resting at its own prompt
            let describedItself = agent != nil || titleWorks != nil
            let endedInWork = agent == .working || agent == .blocked || titleWorks == true || (!describedItself && job == .command)
            if endedInWork, let jobStart, now - jobStart >= timing.minimumCommand { doneAt = now }
            jobStart = nil
            agent = nil
            agentApp = ""
            agentKind = ""
            agentMessage = ""
            titleWorks = nil
            resetFlow()
        }
        job = newJob
        lookForWork(time, now: now)
        if flowed, let lastOutput, now - lastOutput >= timing.quiet {
            if job == .interactive { doneAt = max(doneAt ?? lastOutput, lastOutput) }
            resetFlow()
        }
    }

    /// Did the plain command show that it works since the last look?
    private mutating func lookForWork(_ time: ProcessorTime?, now: Double) {
        guard job == .command else {
            lastWork = nil
            processor = nil
            return
        }
        var latest = lastWork ?? now
        if flowed, let lastOutput { latest = max(latest, lastOutput) }
        if let time {
            // another group (the next command of a loop), or no look yet: nothing to compare with
            if let before = processor, before.time.group == time.group {
                // two looks close together say little: keep the older one
                if now - before.at >= 0.9 {
                    if time.seconds - before.time.seconds >= timing.busyShare * (now - before.at) { latest = now }
                    processor = Sample(time: time, at: now)
                }
            } else {
                processor = Sample(time: time, at: now)
            }
        }
        lastWork = latest
    }

    private mutating func resetFlow() {
        burstStart = nil
        lastOutput = nil
        flowed = false
    }

    // MARK: the answer

    public func activity(now: Double) -> TerminalActivity {
        switch agent {
        case .working: return .working
        case .blocked: return .waiting
        case .done, .idle, .clear: break
        case nil:
            if let titleWorks {
                if titleWorks { return .working }
            } else {
                switch job {
                case .command:
                    if let lastWork, now - lastWork < timing.rest { return .working }
                case .interactive:
                    if flowed, let lastOutput, now - lastOutput < timing.quiet { return .working }
                case .none: break
                }
            }
        }
        if let doneAt, seenAt.map({ $0 < doneAt }) ?? true { return .finished }
        return .idle
    }
}
