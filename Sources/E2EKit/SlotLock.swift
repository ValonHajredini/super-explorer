import Darwin
import Foundation

/// A machine-wide limit on concurrent e2e app instances (several agents run suites at the same time, and past two the
/// launches stall): four lock files, `/private/tmp/se-e2e-slot-{0..3}.lock` (`SE_E2E_SLOTS` overrides the count), held with
/// `flock` for as long as an app runs.
/// `flock` locks belong to the open file, so they also serialise launches inside ONE test process, and the kernel drops
/// them if a test process dies — a crashed suite never leaks a slot.
public final class SlotLock: @unchecked Sendable {
    public static let slotCount: Int = {
        if let raw = ProcessInfo.processInfo.environment["SE_E2E_SLOTS"], let n = Int(raw), (1...8).contains(n) { return n }
        return 4
    }()
    private var fd: Int32
    public let slot: Int

    private init(fd: Int32, slot: Int) {
        self.fd = fd
        self.slot = slot
    }

    /// Wait (polling) until a slot is free; give up after `timeout` seconds.
    public static func acquire(timeout: TimeInterval = 900) async throws -> SlotLock {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            for slot in 0..<slotCount {
                let path = "/private/tmp/se-e2e-slot-\(slot).lock"
                let fd = open(path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o666)
                guard fd >= 0 else { continue }
                if flock(fd, LOCK_EX | LOCK_NB) == 0 { return SlotLock(fd: fd, slot: slot) }
                close(fd)
            }
            if Date() > deadline { throw E2EError.noSlot }
            try await Task.sleep(for: .milliseconds(500))
        }
    }

    public func release() {
        guard fd >= 0 else { return }
        flock(fd, LOCK_UN)
        close(fd)
        fd = -1
    }

    deinit { release() }
}
