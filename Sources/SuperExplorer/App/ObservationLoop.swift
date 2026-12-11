import Observation

/// Re-runs `body` whenever an `@Observable` property it read changes — the bridge from the model to AppKit views.
/// Keep the loop in a property of the owner and capture the owner weakly in `body`; it stops when the owner goes.
final class ObservationLoop {
    private let body: @MainActor () -> Void
    private var cancelled = false

    init(_ body: @escaping @MainActor () -> Void) {
        self.body = body
        run()
    }

    func cancel() { cancelled = true }

    private func run() {
        guard !cancelled else { return }
        withObservationTracking {
            body()
        } onChange: { [weak self] in
            // onChange fires before the new value is stored: read it on the next main-actor turn
            Task { @MainActor [weak self] in self?.run() }
        }
    }
}
