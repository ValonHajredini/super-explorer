import AppKit
import SuperExplorerCore

/// What the driver's `state` answer says about S2 (`features.searchContents`): the match mode, the filters as rows, the snippets the
/// hits carry and how long the main thread stood still while the search ran (e2e only).
enum SearchContentsProbe {
    /// `kind:image`, `modified:last7Days`, `modified:custom:2026-03-01:2026-03-08`, `size:largerThan:2.5:kilobytes`.
    static func describe(_ filter: SearchFilter) -> String {
        switch filter {
        case .kind(let kind): return "kind:\(kind.rawValue)"
        case .modified(let range):
            switch range {
            case .today: return "modified:today"
            case .last7Days: return "modified:last7Days"
            case .last30Days: return "modified:last30Days"
            case .thisYear: return "modified:thisYear"
            case .custom(let from, let to):
                let formatter = ISO8601DateFormatter()
                formatter.formatOptions = [.withFullDate]
                formatter.timeZone = .current
                return "modified:custom:\(formatter.string(from: from)):\(formatter.string(from: to))"
            }
        case .size(let comparison, let amount, let unit): return "size:\(comparison.rawValue):\(amount):\(unit.rawValue)"
        }
    }

    /// How many threads this process has — a search that leaves workers behind shows here.
    static func threadCount() -> Int {
        var list: thread_act_array_t?
        var count: mach_msg_type_number_t = 0
        guard task_threads(mach_task_self_, &list, &count) == KERN_SUCCESS, let list else { return -1 }
        vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: list)), vm_size_t(Int(count) * MemoryLayout<thread_t>.size))
        return Int(count)
    }

    /// The snippet lines the list draws right now, and which part of each is marked (semibold, on the find highlight when the row
    /// is not selected): what the user sees, read back from the cells rather than computed again.
    @MainActor static func snippetMarks() -> [[String: Any]] {
        guard let root = NSApp.windows.first(where: { $0.isKeyWindow })?.contentView ?? NSApp.windows.first?.contentView else { return [] }
        var found: [[String: Any]] = []
        func walk(_ view: NSView) {
            if let field = view as? NSTextField, field.accessibilityIdentifier() == "search.snippet", !field.isHidden {
                let text = field.attributedStringValue
                var marked: [String] = []
                text.enumerateAttribute(.font, in: NSRange(location: 0, length: text.length)) { value, range, _ in
                    guard let font = value as? NSFont else { return }
                    let traits = font.fontDescriptor.object(forKey: .traits) as? [NSFontDescriptor.TraitKey: Any]
                    if let weight = traits?[.weight] as? CGFloat, weight >= 0.2 { marked.append((text.string as NSString).substring(with: range)) }
                }
                found.append(["text": text.string, "marked": marked])
            }
            for sub in view.subviews { walk(sub) }
        }
        walk(root)
        return found
    }

    @MainActor static func snapshot() -> [String: Any] {
        guard let ctx = AppServices.shared.windows.focused?.context else { return [:] }
        let store = ctx.search
        let pane = ctx.model.activePane
        let filters = store.filters(for: pane.id)
        var state: [String: Any] = [
            "match": store.match(for: pane.id).rawValue,
            "defaultMatch": store.defaultMatch.rawValue,
            "filters": filters.map(describe),
            "filterSummary": SearchLabels.filterSummary(filters),
            "stall": StallMeter.shared.json,
            "threads": threadCount(),
            "drawing": SearchResultsTelemetry.json,
            "snippets": snippetMarks(),
        ]
        if let session = store.session(for: pane.id) {
            // what the session is searching with NOW: a test that waits for "done" must know the run it sees is the one for these
            state["sessionMatch"] = session.spec.match.rawValue
            state["sessionFilters"] = session.spec.filters.map(describe)
            // the first rows as the list shows them: which hit carries which snippet, how many matches and on which line
            state["hits"] = session.ordered.prefix(300).map { hit -> [String: Any] in
                [
                    "path": hit.entry.url.path, "name": hit.entry.name, "note": hit.note ?? NSNull(), "matches": hit.matchCount ?? NSNull(),
                    "line": hit.matchLine ?? NSNull(),
                ]
            }
            state["withSnippet"] = session.hits.filter { $0.note != nil }.count
            state["tooLarge"] = session.summary?.contentTooLarge ?? 0
            state["limited"] = session.summary?.contentLimited ?? false
            state["elapsed"] = session.summary?.elapsed ?? NSNull()
        }
        return state
    }
}

/// Measures how long the main thread worked without a break (e2e only): a run-loop observer times every turn of the main run loop from
/// the moment it wakes to the moment it goes back to sleep — in wall-clock time (what the window could not answer: a click, a frame)
/// and in the main thread's CPU time (what the app itself spent; on a Mac that other processes keep busy the wall time also counts the
/// waits for a core, the CPU time does not). A test that must hold on any machine asserts the CPU figures.
/// `search.stall-meter.reset` starts it from zero.
@MainActor
final class StallMeter {
    static let shared = StallMeter()
    private var observer: CFRunLoopObserver?
    nonisolated(unsafe) private var woke: CFTimeInterval = 0
    nonisolated(unsafe) private var wokeCPU: UInt64 = 0
    nonisolated(unsafe) private var maxCPU: Double = 0
    nonisolated(unsafe) private var cpuOver50 = 0
    nonisolated(unsafe) private var cpuOver100 = 0
    nonisolated(unsafe) private var turns = 0
    nonisolated(unsafe) private var maxTurn: Double = 0
    nonisolated(unsafe) private var over16 = 0
    nonisolated(unsafe) private var over33 = 0
    nonisolated(unsafe) private var over50 = 0
    nonisolated(unsafe) private var over100 = 0
    nonisolated(unsafe) private var slowest: [Double] = []

    func start() {
        guard observer == nil else { return }
        let made = Self.makeObserver(for: self)
        CFRunLoopAddObserver(CFRunLoopGetMain(), made, .commonModes)
        observer = made
    }

    /// A C callback on the main run loop must not ask the Swift concurrency runtime where it runs: `MainActor.assumeIsolated` here
    /// crashed the app under e2e (SIGSEGV in `swift_task_isMainExecutorImpl`; `MainThreadStalls` crashed the same way). The closure is
    /// made `nonisolated` + `@Sendable`, so it carries no isolation check; it only ever runs on the main thread (it is added to the main
    /// run loop), which is what makes the `nonisolated(unsafe)` counters safe.
    nonisolated private static func makeObserver(for meter: StallMeter) -> CFRunLoopObserver {
        let activities: CFRunLoopActivity = [.afterWaiting, .beforeWaiting]
        return CFRunLoopObserverCreateWithHandler(nil, activities.rawValue, true, 0) { @Sendable [weak meter] _, activity in
            meter?.note(activity)
        }
    }

    func reset() {
        SearchResultsTelemetry.reset()
        turns = 0
        maxTurn = 0
        over16 = 0
        over33 = 0
        over50 = 0
        over100 = 0
        slowest = []
        maxCPU = 0
        cpuOver50 = 0
        cpuOver100 = 0
    }

    nonisolated private func note(_ activity: CFRunLoopActivity) {
        let now = CACurrentMediaTime()
        if activity == .afterWaiting {
            woke = now
            wokeCPU = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            return
        }
        guard woke > 0 else { return }
        let ms = (now - woke) * 1000
        let cpuMs = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) &- wokeCPU) / 1_000_000
        woke = 0
        maxCPU = max(maxCPU, cpuMs)
        if cpuMs >= 50 { cpuOver50 += 1 }
        if cpuMs >= 100 { cpuOver100 += 1 }
        turns += 1
        maxTurn = max(maxTurn, ms)
        if ms >= 16 { over16 += 1 }
        if ms >= 33 { over33 += 1 }
        if ms >= 50 { over50 += 1 }
        if ms >= 100 { over100 += 1 }
        if ms >= 16 {
            slowest.append((ms * 10).rounded() / 10)
            if slowest.count > 40 { slowest.removeFirst() }
        }
    }

    var json: [String: Any] {
        ["running": observer != nil, "turns": turns, "maxTurnMs": maxTurn, "over16ms": over16, "over33ms": over33, "over50ms": over50, "over100ms": over100, "slowMs": slowest,
         "maxCpuMs": maxCPU, "cpuOver50ms": cpuOver50, "cpuOver100ms": cpuOver100]
    }
}
