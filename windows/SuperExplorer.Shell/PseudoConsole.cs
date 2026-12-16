using System.ComponentModel;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;

namespace SuperExplorer.Shell;

/// <summary>
/// One program in a ConPTY pseudo console, inside a Job Object of its own: everything it starts is in the job, and ending the
/// session ends the job, so nothing is ever looked for by name. The job is also closed with the app's process, however that ends.
/// Output is read on a thread of its own; <see cref="Output"/> may block to hold the program back.
/// </summary>
public sealed class PseudoConsoleSession : IDisposable
{
    private readonly object gate = new();
    private readonly SafeFileHandle job;
    private readonly FileStream input;
    private readonly FileStream output;
    private readonly IntPtr process;
    private IntPtr console;
    private bool ended;

    public int ProcessId { get; }

    /// <summary>What the program printed (UTF-8, VT sequences). On the reader's thread.</summary>
    public event Action<byte[]>? Output;
    /// <summary>The program ended by itself, with this code. On a thread of its own, after its last output.</summary>
    public event Action<int>? Exited;

    private readonly Thread reader;
    private readonly Thread waiter;
    private readonly ManualResetEventSlim started = new(false);

    private PseudoConsoleSession(IntPtr console, IntPtr process, int processId, SafeFileHandle job, FileStream input, FileStream output)
    {
        this.console = console;
        this.process = process;
        ProcessId = processId;
        this.job = job;
        this.input = input;
        this.output = output;
        reader = new Thread(Read) { IsBackground = true, Name = "conpty-read" };
        reader.Start();
        waiter = new Thread(Wait) { IsBackground = true, Name = "conpty-wait" };
        waiter.Start();
    }

    /// <summary>Lets the output and the exit be told; call once the events have their listeners.</summary>
    public void Begin() => started.Set();

    /// <summary>Starts <paramref name="commandLine"/> in <paramref name="folder"/>. Throws <see cref="Win32Exception"/> or <see cref="IOException"/>.</summary>
    public static PseudoConsoleSession Start(string commandLine, string folder, IReadOnlyDictionary<string, string> environment,
        IReadOnlyCollection<string> withoutPrefixes, int columns, int rows)
    {
        if (!CreatePipe(out var inputRead, out var inputWrite, IntPtr.Zero, 0)) throw new Win32Exception();
        if (!CreatePipe(out var outputRead, out var outputWrite, IntPtr.Zero, 0))
        {
            inputRead.Dispose();
            inputWrite.Dispose();
            throw new Win32Exception();
        }
        var console = IntPtr.Zero;
        var attributes = IntPtr.Zero;
        var block = IntPtr.Zero;
        SafeFileHandle? job = null;
        var made = false;
        try
        {
            var result = CreatePseudoConsole(Size(columns, rows), inputRead, outputWrite, 0, out console);
            if (result != 0) throw new Win32Exception(result);
            // the console holds its own ends now
            inputRead.Dispose();
            outputWrite.Dispose();

            job = CreateJobObject(IntPtr.Zero, null);
            if (job.IsInvalid) throw new Win32Exception();
            var limits = new JOBOBJECT_EXTENDED_LIMIT_INFORMATION();
            limits.BasicLimitInformation.LimitFlags = JobObjectLimitKillOnJobClose;
            if (!SetInformationJobObject(job, JobObjectExtendedLimitInformation, ref limits, Marshal.SizeOf<JOBOBJECT_EXTENDED_LIMIT_INFORMATION>()))
                throw new Win32Exception();

            var size = IntPtr.Zero;
            InitializeProcThreadAttributeList(IntPtr.Zero, 1, 0, ref size);
            attributes = Marshal.AllocHGlobal(size);
            if (!InitializeProcThreadAttributeList(attributes, 1, 0, ref size)) throw new Win32Exception();
            if (!UpdateProcThreadAttribute(attributes, 0, PseudoConsoleAttribute, console, IntPtr.Size, IntPtr.Zero, IntPtr.Zero))
                throw new Win32Exception();

            var startup = new STARTUPINFOEX();
            startup.StartupInfo.cb = Marshal.SizeOf<STARTUPINFOEX>();
            // without this a program inherits the app's own redirected output instead of the console's
            startup.StartupInfo.dwFlags = StartfUseStdHandles;
            startup.lpAttributeList = attributes;

            block = Marshal.StringToHGlobalUni(EnvironmentBlock(environment, withoutPrefixes));
            var line = new System.Text.StringBuilder(commandLine);
            if (!CreateProcess(null, line, IntPtr.Zero, IntPtr.Zero, false,
                    ExtendedStartupInfoPresent | CreateUnicodeEnvironment | CreateSuspended, block, folder, ref startup, out var info))
                throw new Win32Exception();
            if (!AssignProcessToJobObject(job, info.hProcess))
            {
                var error = Marshal.GetLastWin32Error();
                TerminateProcess(info.hProcess, 1);
                CloseHandle(info.hThread);
                CloseHandle(info.hProcess);
                throw new Win32Exception(error);
            }
            ResumeThread(info.hThread);
            CloseHandle(info.hThread);
            var session = new PseudoConsoleSession(console, info.hProcess, info.dwProcessId, job,
                new FileStream(inputWrite, FileAccess.Write, 1), new FileStream(outputRead, FileAccess.Read, 1));
            made = true;
            return session;
        }
        finally
        {
            if (attributes != IntPtr.Zero)
            {
                DeleteProcThreadAttributeList(attributes);
                Marshal.FreeHGlobal(attributes);
            }
            if (block != IntPtr.Zero) Marshal.FreeHGlobal(block);
            inputRead.Dispose();
            outputWrite.Dispose();
            if (!made)
            {
                inputWrite.Dispose();
                outputRead.Dispose();
                if (console != IntPtr.Zero) ClosePseudoConsole(console);
                job?.Dispose();
            }
        }
    }

    private static string EnvironmentBlock(IReadOnlyDictionary<string, string> added, IReadOnlyCollection<string> withoutPrefixes)
    {
        var all = new SortedDictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        foreach (System.Collections.DictionaryEntry pair in System.Environment.GetEnvironmentVariables())
            if (pair.Key is string key && pair.Value is string value && !withoutPrefixes.Any(p => key.StartsWith(p, StringComparison.OrdinalIgnoreCase)))
                all[key] = value;
        foreach (var (key, value) in added) all[key] = value;
        return string.Concat(all.Select(p => p.Key + "=" + p.Value + "\0")) + "\0";
    }

    private void Read()
    {
        started.Wait();
        var buffer = new byte[16 * 1024];
        try
        {
            int read;
            while ((read = output.Read(buffer, 0, buffer.Length)) > 0)
            {
                if (ended) continue; // drained so that closing the console does not block
                Output?.Invoke(buffer[..read]);
            }
        }
        catch (Exception e) when (e is IOException or ObjectDisposedException) { }
    }

    private void Wait()
    {
        started.Wait();
        WaitForSingleObject(process, uint.MaxValue);
        if (ended) return;
        GetExitCodeProcess(process, out var code);
        // closing the console flushes what it still holds, and ends the output
        CloseConsole();
        reader.Join(TimeSpan.FromSeconds(2));
        Exited?.Invoke(code);
    }

    /// <summary>Keys, a paste, a drop. Nothing happens once the program is gone.</summary>
    public void Write(byte[] data)
    {
        lock (gate)
        {
            if (ended) return;
            try
            {
                input.Write(data);
                input.Flush();
            }
            catch (Exception e) when (e is IOException or ObjectDisposedException) { }
        }
    }

    public void Resize(int columns, int rows)
    {
        lock (gate)
            if (!ended && console != IntPtr.Zero) ResizePseudoConsole(console, Size(columns, rows));
    }

    /// <summary>The ids of the processes in the job (the shell and everything it started that still runs).</summary>
    public IReadOnlyList<int> ProcessIds()
    {
        const int room = 512;
        var size = 8 + room * IntPtr.Size;
        var buffer = Marshal.AllocHGlobal(size);
        try
        {
            if (job.IsClosed || !QueryInformationJobObject(job, JobObjectBasicProcessIdList, buffer, size, IntPtr.Zero)) return [];
            var count = Math.Min(Marshal.ReadInt32(buffer, 4), room);
            var ids = new List<int>(count);
            for (var i = 0; i < count; i++) ids.Add((int)Marshal.ReadIntPtr(buffer, 8 + i * IntPtr.Size));
            return ids;
        }
        finally { Marshal.FreeHGlobal(buffer); }
    }

    private void CloseConsole()
    {
        IntPtr closing;
        lock (gate)
        {
            closing = console;
            console = IntPtr.Zero;
        }
        if (closing != IntPtr.Zero) ClosePseudoConsole(closing);
    }

    /// <summary>
    /// Ends the session: the console is closed (its programs are told), and whatever of the job still runs shortly after is ended.
    /// Returns at once. Should the app itself end first, the closing of the job's handle does the same.
    /// </summary>
    public void Dispose()
    {
        lock (gate)
        {
            if (ended) return;
            ended = true;
        }
        started.Set();
        Task.Run(() =>
        {
            var closing = Task.Run(CloseConsole);
            WaitForSingleObject(process, 1500);
            TerminateJobObject(job, 1);
            closing.Wait(TimeSpan.FromSeconds(5));
            if (waiter.Join(TimeSpan.FromSeconds(3))) CloseHandle(process);
            job.Dispose();
            try { input.Dispose(); } catch (IOException) { }
            reader.Join(TimeSpan.FromSeconds(2));
            try { output.Dispose(); } catch (IOException) { }
        });
    }

    private static COORD Size(int columns, int rows) =>
        new() { X = (short)Math.Clamp(columns, 2, 1000), Y = (short)Math.Clamp(rows, 1, 1000) };

    // MARK: Win32

    private const uint ExtendedStartupInfoPresent = 0x00080000, CreateUnicodeEnvironment = 0x00000400, CreateSuspended = 0x00000004;
    private const int StartfUseStdHandles = 0x100;
    private static readonly IntPtr PseudoConsoleAttribute = 0x00020016;
    private const int JobObjectBasicProcessIdList = 3, JobObjectExtendedLimitInformation = 9;
    private const uint JobObjectLimitKillOnJobClose = 0x2000;

    [StructLayout(LayoutKind.Sequential)]
    private struct COORD { public short X, Y; }

    [StructLayout(LayoutKind.Sequential)]
    private struct STARTUPINFO
    {
        public int cb;
        public IntPtr lpReserved, lpDesktop, lpTitle;
        public int dwX, dwY, dwXSize, dwYSize, dwXCountChars, dwYCountChars, dwFillAttribute, dwFlags;
        public short wShowWindow, cbReserved2;
        public IntPtr lpReserved2, hStdInput, hStdOutput, hStdError;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct STARTUPINFOEX
    {
        public STARTUPINFO StartupInfo;
        public IntPtr lpAttributeList;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct PROCESS_INFORMATION
    {
        public IntPtr hProcess, hThread;
        public int dwProcessId, dwThreadId;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct JOBOBJECT_BASIC_LIMIT_INFORMATION
    {
        public long PerProcessUserTimeLimit, PerJobUserTimeLimit;
        public uint LimitFlags;
        public UIntPtr MinimumWorkingSetSize, MaximumWorkingSetSize;
        public uint ActiveProcessLimit;
        public UIntPtr Affinity;
        public uint PriorityClass, SchedulingClass;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct IO_COUNTERS
    {
        public ulong ReadOperationCount, WriteOperationCount, OtherOperationCount, ReadTransferCount, WriteTransferCount, OtherTransferCount;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct JOBOBJECT_EXTENDED_LIMIT_INFORMATION
    {
        public JOBOBJECT_BASIC_LIMIT_INFORMATION BasicLimitInformation;
        public IO_COUNTERS IoInfo;
        public UIntPtr ProcessMemoryLimit, JobMemoryLimit, PeakProcessMemoryUsed, PeakJobMemoryUsed;
    }

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool CreatePipe(out SafeFileHandle read, out SafeFileHandle write, IntPtr security, int size);
    [DllImport("kernel32.dll")]
    private static extern int CreatePseudoConsole(COORD size, SafeFileHandle input, SafeFileHandle output, uint flags, out IntPtr console);
    [DllImport("kernel32.dll")]
    private static extern int ResizePseudoConsole(IntPtr console, COORD size);
    [DllImport("kernel32.dll")]
    private static extern void ClosePseudoConsole(IntPtr console);
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool InitializeProcThreadAttributeList(IntPtr list, int count, int flags, ref IntPtr size);
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool UpdateProcThreadAttribute(IntPtr list, uint flags, IntPtr attribute, IntPtr value, IntPtr size, IntPtr previous, IntPtr returnSize);
    [DllImport("kernel32.dll")]
    private static extern void DeleteProcThreadAttributeList(IntPtr list);
    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode, EntryPoint = "CreateProcessW")]
    private static extern bool CreateProcess(string? application, System.Text.StringBuilder commandLine, IntPtr processAttributes,
        IntPtr threadAttributes, bool inherit, uint flags, IntPtr environment, string folder, ref STARTUPINFOEX startup, out PROCESS_INFORMATION info);
    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode, EntryPoint = "CreateJobObjectW")]
    private static extern SafeFileHandle CreateJobObject(IntPtr security, string? name);
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool SetInformationJobObject(SafeFileHandle job, int kind, ref JOBOBJECT_EXTENDED_LIMIT_INFORMATION info, int size);
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool QueryInformationJobObject(SafeFileHandle job, int kind, IntPtr info, int size, IntPtr returned);
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool AssignProcessToJobObject(SafeFileHandle job, IntPtr process);
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool TerminateJobObject(SafeFileHandle job, uint code);
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool TerminateProcess(IntPtr process, uint code);
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern uint ResumeThread(IntPtr thread);
    [DllImport("kernel32.dll")]
    private static extern uint WaitForSingleObject(IntPtr handle, uint milliseconds);
    [DllImport("kernel32.dll")]
    private static extern bool GetExitCodeProcess(IntPtr process, out int code);
    [DllImport("kernel32.dll")]
    private static extern bool CloseHandle(IntPtr handle);
}
