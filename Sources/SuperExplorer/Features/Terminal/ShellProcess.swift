import AppKit
import Darwin
import SuperExplorerCore

/// One shell on a pseudo-terminal (TM1). We start it ourselves (`forkpty`), so we know its pid and end it properly: SwiftTerm
/// draws, this owns the process.
///
/// **Ending a shell signals only what we started**: the shell's own process group (it is the session leader), never by name.
/// Closing our end of the pseudo-terminal hangs up whatever the shell runs in the foreground, as closing a Terminal window does.
final class ShellProcess {
    let pid: pid_t
    /// What the program printed, on the main thread, in order.
    var onData: (([UInt8]) -> Void)?
    /// The shell ended (and was reaped): its wait status.
    var onExit: ((Int32) -> Void)?

    private var master: Int32
    private var reader: DispatchSourceRead?
    private var writer: DispatchIO?
    private var monitor: DispatchSourceProcess?
    private(set) var exitStatus: Int32?
    private var ended = false
    /// Shells that are not reaped yet: a session that is gone must not leave a zombie (or a shell that ignored the hangup).
    private static var unreaped: [pid_t: ShellProcess] = [:]

    init?(executable: String, argv: [String], environment: [String: String], folder: String, columns: Int, rows: Int) {
        // everything the child needs is allocated before the fork: between fork and exec only system calls are made
        let cArgs = argv.map { strdup($0) } + [nil]
        let cEnv = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        let cPath = strdup(executable)
        let cFolder = strdup(folder)
        defer {
            (cArgs + cEnv + [cPath, cFolder]).forEach { free($0) }
        }
        let openFiles = min(getdtablesize(), 65_536)
        var size = winsize(ws_row: UInt16(rows), ws_col: UInt16(columns), ws_xpixel: 0, ws_ypixel: 0)
        var fd: Int32 = -1
        let child = cArgs.withUnsafeBufferPointer { args in
            cEnv.withUnsafeBufferPointer { env in
                let child = forkpty(&fd, nil, nil, &size)
                if child == 0 {
                    var open: Int32 = 3  // the shell inherits nothing of the app's: its files, its sockets, other shells
                    while open < openFiles {
                        close(open)
                        open += 1
                    }
                    var number: Int32 = 1
                    while number < NSIG {  // what the app ignores (SIGPIPE) must not stay ignored in the user's programs
                        signal(number, SIG_DFL)
                        number += 1
                    }
                    var none = sigset_t()
                    sigprocmask(SIG_SETMASK, &none, nil)
                    _ = chdir(cFolder)
                    execve(cPath, args.baseAddress, env.baseAddress)
                    _exit(127)
                }
                return child
            }
        }
        guard child > 0, fd >= 0 else { return nil }
        pid = child
        master = fd
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)
        // the line editor counts characters, not bytes, when erasing (Terminal.app sets it too)
        var modes = termios()
        if tcgetattr(fd, &modes) == 0 {
            modes.c_iflag |= tcflag_t(IUTF8)
            tcsetattr(fd, TCSANOW, &modes)
        }
        writer = PtyWriter.channel(to: fd)
        reader = PtyReader.start(fd: fd) { [weak self] bytes in self?.onData?(bytes) }
        let exit = DispatchSource.makeProcessSource(identifier: child, eventMask: .exit, queue: .main)
        exit.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.reap() } }
        monitor = exit
        Self.unreaped[child] = self
        exit.activate()
    }

    func write(_ bytes: [UInt8]) {
        guard !ended, exitStatus == nil, let writer, !bytes.isEmpty else { return }
        PtyWriter.write(bytes, to: writer)
    }

    func resize(columns: Int, rows: Int, width: Int, height: Int) {
        // a shell that is gone has closed its descriptor: the number may be another terminal's by now
        guard !ended, exitStatus == nil, master >= 0 else { return }
        var size = winsize(ws_row: UInt16(clamping: rows), ws_col: UInt16(clamping: columns), ws_xpixel: UInt16(clamping: width), ws_ypixel: UInt16(clamping: height))
        _ = ioctl(master, TIOCSWINSZ, &size)
    }

    /// The folder the shell is in now, as the system knows it (no hook in the user's startup files needed).
    var workingDirectory: String? {
        guard exitStatus == nil else { return nil }
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        return withUnsafeBytes(of: &info.pvi_cdir.vip_path) { raw in
            String(decoding: raw.prefix(while: { $0 != 0 }), as: UTF8.self)
        }
    }

    /// The process group a command runs in, when something other than the shell has the terminal (a build, `ssh`, `vim`, a nested
    /// shell). `nil` = the shell is at its prompt (or runs only its own builtins), or is gone. Background jobs do not count.
    var foregroundJob: pid_t? {
        guard exitStatus == nil, !ended else { return nil }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        let foreground = pid_t(info.e_tpgid)
        return foreground > 0 && foreground != pid_t(info.pbi_pgid) ? foreground : nil
    }

    /// The terminal hands over whole lines: no line editor has it (zsh and bash switch this off while their prompt takes keys),
    /// so whoever reads now is a builtin such as `read`, or nothing reads at all while a command runs.
    var readsWholeLines: Bool {
        guard exitStatus == nil, !ended, master >= 0 else { return false }
        var modes = termios()
        return tcgetattr(master, &modes) == 0 && modes.c_lflag & tcflag_t(ICANON) != 0
    }

    /// The processor time that everything in the process group which has the terminal has used so far, its ended children included (a
    /// compiler's many short-lived helpers): whether a command does anything or only waits (X28). About 15 µs.
    var processorTime: ShellActivity.ProcessorTime? {
        guard exitStatus == nil, !ended else { return nil }
        let group = foregroundJob ?? pid
        var ticks: UInt64 = 0
        for member in Self.members(ofGroup: group) {
            var usage = rusage_info_v1()
            let result = withUnsafeMutablePointer(to: &usage) { pointer in
                pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(member, RUSAGE_INFO_V1, $0) }
            }
            guard result == 0 else { continue }  // it has just ended, or it is somebody else's (`sudo`)
            ticks += usage.ri_user_time + usage.ri_system_time + usage.ri_child_user_time + usage.ri_child_system_time
        }
        return ShellActivity.ProcessorTime(group: group, seconds: Double(ticks) * Self.secondsPerTick)
    }

    /// The system counts processor time in its own clock's ticks (on Apple silicon not nanoseconds).
    private static let secondsPerTick: Double = {
        var base = mach_timebase_info()
        mach_timebase_info(&base)
        return Double(base.numer) / Double(max(1, base.denom)) / 1e9
    }()

    private static func members(ofGroup group: pid_t) -> [pid_t] {
        var members = [pid_t](repeating: 0, count: 64)
        let count = proc_listpgrppids(group, &members, Int32(members.count * MemoryLayout<pid_t>.size))
        return members.prefix(Int(max(0, count))).filter { $0 > 0 }
    }

    /// What runs in the process group `group`, as a command line — of its leader, or of another member when the leader has ended
    /// (the first program of a pipeline).
    static func commandLine(ofGroup group: pid_t) -> String? {
        for pid in [group] + members(ofGroup: group).filter({ $0 != group }) {
            if let line = ProcessArguments.commandLine(ProcessArguments.parse(arguments(of: pid))) { return line }
        }
        return nil
    }

    private static func arguments(of pid: pid_t) -> [UInt8] {
        var name: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&name, 3, nil, &size, nil, 0) == 0, size > 0 else { return [] }
        var data = [UInt8](repeating: 0, count: size)
        guard sysctl(&name, 3, &data, &size, nil, 0) == 0 else { return [] }
        return Array(data.prefix(size))
    }

    /// Hang up: the shell's process group gets SIGHUP, our end of the terminal closes, and a shell that is still there two
    /// seconds later is killed.
    func end() {
        guard !ended else { return }
        ended = true
        onData = nil
        onExit = nil
        if exitStatus == nil { kill(-pid, SIGHUP) }
        closeTerminal()
        guard exitStatus == nil else { return }
        let pid = pid
        Task {
            try? await Task.sleep(for: .seconds(2))
            // still ours while it is not reaped, so the number cannot belong to anybody else
            if Self.unreaped[pid] != nil { kill(-pid, SIGKILL) }
        }
    }

    /// The app is quitting: hang every shell up now (there is no time to wait for them).
    static func hangUpAll() {
        for process in unreaped.values {
            kill(-process.pid, SIGHUP)
            process.closeTerminal()
        }
    }

    private func closeTerminal() {
        writer?.close(flags: .stop)
        writer = nil
        reader?.cancel()  // closes `master`
        reader = nil
        master = -1
    }

    private func reap() {
        guard exitStatus == nil else { return }
        var status: Int32 = 0
        // only the exit event calls this, so the wait returns at once. No WNOHANG: macOS can report the exit a moment before the
        // process can be reaped, and the event does not come again
        while waitpid(pid, &status, 0) == -1, errno == EINTR {}
        exitStatus = status
        monitor?.cancel()
        monitor = nil
        Self.unreaped[pid] = nil
        onExit?(status)
    }
}

/// Reading happens on a queue of its own. It waits when the main thread is behind (`yes` then runs at the speed of the screen,
/// as in Terminal) instead of piling output up in memory.
nonisolated enum PtyReader {
    static func start(fd: Int32, deliver: @escaping @MainActor @Sendable ([UInt8]) -> Void) -> DispatchSourceRead {
        let queue = DispatchQueue(label: "app.superexplorer.terminal.read", qos: .userInitiated)
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        // four chunks may be on their way to the screen (signalled, not the initial value: a semaphore must not die below it)
        let room = DispatchSemaphore(value: 0)
        for _ in 0..<4 { room.signal() }
        source.setEventHandler { [weak source] in
            var buffer = [UInt8](repeating: 0, count: 32 * 1024)
            let count = read(fd, &buffer, buffer.count)
            if count > 0 {
                let chunk = Array(buffer[0..<count])
                room.wait()
                DispatchQueue.main.async {
                    deliver(chunk)
                    room.signal()
                }
            } else if count == 0 || (errno != EAGAIN && errno != EINTR) {
                source?.cancel()  // the other end is closed
            }
        }
        source.setCancelHandler { close(fd) }
        source.activate()
        return source
    }
}

/// Writing, off the main thread (a program that does not read must not stall the app). Both live outside the main actor: their
/// handlers run on global queues.
nonisolated enum PtyWriter {
    /// A channel on its own copy of the terminal's descriptor, closed when the channel is.
    static func channel(to fd: Int32) -> DispatchIO {
        let writeEnd = dup(fd)
        _ = fcntl(writeEnd, F_SETFD, FD_CLOEXEC)
        return DispatchIO(type: .stream, fileDescriptor: writeEnd, queue: .global(qos: .userInitiated)) { _ in close(writeEnd) }
    }

    static func write(_ bytes: [UInt8], to channel: DispatchIO) {
        let data = bytes.withUnsafeBytes { DispatchData(bytes: $0) }
        channel.write(offset: 0, data: data, queue: .global(qos: .userInitiated)) { _, _, _ in }
    }
}
