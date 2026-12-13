import Darwin
import Foundation

/// When a process started, from the kernel (`proc_pidinfo` / `PROC_PIDTBSDINFO`). `NSRunningApplication.launchDate` is `nil` for an
/// app that was not launched through Launch Services — Finder is one — so the takeover asks the kernel instead (X8b).
public enum ProcessStart {
    /// The start time of process `pid`; `nil` when the process is gone or the kernel gives no answer.
    public static func date(of pid: Int32) -> Date? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        guard info.pbi_start_tvsec > 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(info.pbi_start_tvsec) + TimeInterval(info.pbi_start_tvusec) / 1_000_000)
    }

    /// The start of Finder as the takeover reads it: what Launch Services reports, else the kernel's start time of the process.
    /// `nil` when neither is known — the takeover then takes nothing.
    /// The kernel is only asked (the autoclosure only runs) when Launch Services has no date: the takeover reads this ten times a second.
    public static func effective(reportedLaunchDate: Date?, processStart: @autoclosure () -> Date?) -> Date? { reportedLaunchDate ?? processStart() }
}
