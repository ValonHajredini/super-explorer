import Foundation
import Synchronization
import SuperExplorerCore

/// What the spreadsheet reader has done (the driver reads it: `features.preview-sheet`).
nonisolated struct SheetLoadStats: Sendable {
    var requests = 0
    var opened = 0
    var tables = 0
    var cancelled = 0
    var failed = 0
    var inFlight = 0
    var peakInFlight = 0
}

/// Reads spreadsheets off the main thread, bounded and cancellable. Parsing is CPU work, so at most `maxConcurrent` run at once,
/// the newest request first (`LIFOGate`): arrowing through a folder of workbooks faster than they parse leaves the ones stepped past
/// in the queue, where their cancelled task takes them out, and a parse that is already running notices the cancel at its next
/// check (every few thousand rows / elements) and stops.
nonisolated enum SheetLoading {
    static let maxConcurrent = 2
    private static let gate = LIFOGate(limit: maxConcurrent)
    private static let statistics = Mutex(SheetLoadStats())
    static var stats: SheetLoadStats { statistics.withLock { $0 } }

    /// e2e only (`SE_E2E=1` + `SE_SHEET_DELAY_MS`): every read waits this long (cancellably) once it has its slot, so a test can step
    /// on faster than workbooks parse and watch the stepped-past ones be cancelled.
    private static let e2eDelayMilliseconds: Int = {
        let env = ProcessInfo.processInfo.environment
        guard env["SE_E2E"] == "1" else { return 0 }
        return env["SE_SHEET_DELAY_MS"].flatMap { Int($0) }.map { max(0, $0) } ?? 0
    }()

    /// The cancel the readers poll: the task that runs them was cancelled.
    private static let taskCancel = SheetCancel { Task.isCancelled }

    /// Open the file. `.failure(.cancelled)` = the selection moved on (nobody is waiting for it).
    @concurrent
    static func open(_ url: URL, format: SheetFormat) async -> Result<SheetWorkbook, SheetError> {
        await run(count: \.opened) { try SheetWorkbook.open(url: url, format: format, cancel: taskCancel) }
    }

    /// Read sheet `index` of an opened workbook.
    @concurrent
    static func table(_ workbook: SheetWorkbook, at index: Int) async -> Result<SheetTable, SheetError> {
        await run(count: \.tables) { try workbook.table(at: index, cancel: taskCancel) }
    }

    private static func run<T: Sendable>(count: WritableKeyPath<SheetLoadStats, Int>, _ work: () throws -> T) async -> Result<T, SheetError> {
        statistics.withLock { $0.requests += 1 }
        do { try await gate.acquire() } catch {
            statistics.withLock { $0.cancelled += 1 }
            return .failure(.cancelled)
        }
        statistics.withLock {
            $0.inFlight += 1
            $0.peakInFlight = max($0.peakInFlight, $0.inFlight)
        }
        if e2eDelayMilliseconds > 0 { try? await Task.sleep(for: .milliseconds(e2eDelayMilliseconds)) }
        var result: Result<T, SheetError>
        if Task.isCancelled {
            result = .failure(.cancelled)
        } else {
            do { result = .success(try work()) } catch let error as SheetError { result = .failure(error) } catch { result = .failure(.unreadable) }
        }
        if Task.isCancelled { result = .failure(.cancelled) }
        await gate.release()
        statistics.withLock {
            $0.inFlight -= 1
            switch result {
            case .success: $0[keyPath: count] += 1
            case .failure(.cancelled): $0.cancelled += 1
            case .failure: $0.failed += 1
            }
        }
        return result
    }
}
