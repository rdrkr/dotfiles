using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.IO;
using System.IO.MemoryMappedFiles;
using System.IO.Pipes;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;

/// <summary>
/// Shows Rex the program and directory of a pane that runs inside the status bar's
/// psmux, for its tab icon and for the directory of new tabs, splits and windows.
/// The counterpart of .config/tmux/scripts/rex-leader.pl.
/// </summary>
/// <remarks>
/// Rex takes both from the newest process on the pane's console: its argv[0] and its
/// working directory. Under psmux that is always the psmux client, as programs run on
/// a console of psmux's own, and psmux doesn't pass on directories that shells report.
/// So the shell inside psmux publishes the name of what it runs and its directory, and
/// the shell outside keeps an idle process with both on the pane's console. Loaded by
/// Start-RexTabIcon in profile.ps1.
/// </remarks>
public static class RexTabIcon
{
    /// <summary>Time between two looks at the running program.</summary>
    private static readonly TimeSpan Interval = TimeSpan.FromSeconds(1);

    /// <summary>Size in bytes of the shared memory that holds what is published.</summary>
    private const int Capacity = 4096;

    /// <summary>The shared memory of this pane, kept open for the process's lifetime.</summary>
    private static MemoryMappedFile shared;

    /// <summary>Signalled when the content of <see cref="shared"/> has changed.</summary>
    private static EventWaitHandle changed;

    /// <summary>Guards <see cref="program"/>, <see cref="directory"/> and their publishing.</summary>
    private static readonly object Gate = new object();

    /// <summary>The program and directory this shell published last.</summary>
    private static string program = "", directory = "";

    /// <summary>Shows the published program and directory, from the shell outside psmux.</summary>
    /// <param name="pane">The ID of the Rex pane.</param>
    public static void Show(string pane)
    {
        IDisposable standIn = null;
        var shown = "";
        Run(pane, () =>
        {
            changed.WaitOne();
            var published = Read();
            var parts = published.Split('\n');
            if (parts.Length != 2 || parts[0].Length == 0 || published == shown) return;
            var previous = standIn;
            standIn = StartStandIn(parts[0], Directory.Exists(parts[1]) ? parts[1] : null);
            shown = published;
            if (previous != null) previous.Dispose();
        });
    }

    /// <summary>Publishes the program this shell runs, from the shell inside psmux.</summary>
    /// <param name="pane">The ID of the Rex pane.</param>
    public static void Publish(string pane)
    {
        var last = new uint[0];
        Run(pane, () =>
        {
            var console = ConsoleProcesses();
            // Published once unchanged for an interval, so short commands don't flicker.
            if (console.SequenceEqual(last)) Update(ref program, ForegroundName(console));
            last = console;
            Thread.Sleep(Interval);
        });
    }

    /// <summary>Publishes this shell's directory, from the shell inside psmux.</summary>
    /// <param name="path">The full path of the directory.</param>
    public static void SetDirectory(string path)
    {
        if (shared != null) Update(ref directory, path);
    }

    /// <summary>Opens the pane's shared memory and repeats a step on a background thread.</summary>
    /// <param name="pane">The ID of the Rex pane.</param>
    /// <param name="step">The work to repeat; it waits by itself for its next turn.</param>
    private static void Run(string pane, Action step)
    {
        if (shared != null) return;
        var name = "Local\\rex-tab-icon-" + pane.Replace(':', '-');
        changed = new EventWaitHandle(false, EventResetMode.AutoReset, name + "-changed");
        shared = MemoryMappedFile.CreateOrOpen(name, Capacity);
        new Thread(() =>
        {
            while (true)
            {
                try { step(); } catch (Exception) { Thread.Sleep(Interval); }
            }
        }) { IsBackground = true, Name = "RexTabIcon" }.Start();
    }

    /// <summary>Reads what is published.</summary>
    /// <returns>The program and the directory on two lines, or an empty string.</returns>
    private static string Read()
    {
        var bytes = new byte[Capacity];
        using (var view = shared.CreateViewAccessor()) view.ReadArray(0, bytes, 0, Capacity);
        return Encoding.UTF8.GetString(bytes).TrimEnd('\0');
    }

    /// <summary>Changes the program or the directory and publishes both.</summary>
    /// <param name="field">The one to change.</param>
    /// <param name="value">Its new value.</param>
    private static void Update(ref string field, string value)
    {
        lock (Gate)
        {
            if (field == value) return;
            field = value;
            var text = Encoding.UTF8.GetBytes(program + "\n" + directory);
            if (text.Length > Capacity) return;
            var bytes = new byte[Capacity];
            text.CopyTo(bytes, 0);
            using (var view = shared.CreateViewAccessor()) view.WriteArray(0, bytes, 0, Capacity);
            changed.Set();
        }
    }

    /// <summary>Lists the processes on this process's console.</summary>
    /// <returns>Their IDs, newest first.</returns>
    private static uint[] ConsoleProcesses()
    {
        var ids = new uint[256];
        var count = GetConsoleProcessList(ids, (uint)ids.Length);
        return ids.Take((int)Math.Min(count, (uint)ids.Length)).ToArray();
    }

    /// <summary>Names the program this shell runs, or the shell itself at its prompt.</summary>
    /// <param name="console">The processes on the console, newest first.</param>
    /// <returns>The name of the executable, without its extension.</returns>
    private static string ForegroundName(uint[] console)
    {
        var processes = Processes();
        var current = (uint)Environment.ProcessId;
        do
        {
            var child = console.FirstOrDefault(id => processes.ContainsKey(id) && processes[id].ParentId == current);
            if (child == 0) break;
            current = child;
        } while (processes[current].Name.Equals("cmd.exe", StringComparison.OrdinalIgnoreCase)); // .cmd shims
        return Path.GetFileNameWithoutExtension(processes[current].Name);
    }

    /// <summary>Takes a snapshot of all processes.</summary>
    /// <returns>Each process's name and parent, by process ID.</returns>
    private static Dictionary<uint, ProcessEntry> Processes()
    {
        var result = new Dictionary<uint, ProcessEntry>();
        var snapshot = CreateToolhelp32Snapshot(SnapProcess, 0);
        if (snapshot == new IntPtr(-1)) throw new Win32Exception();
        try
        {
            var entry = new ProcessEntry { Size = (uint)Marshal.SizeOf<ProcessEntry>() };
            for (var more = Process32FirstW(snapshot, ref entry); more; more = Process32NextW(snapshot, ref entry))
                result[entry.Id] = entry;
        }
        finally { CloseHandle(snapshot); }
        return result;
    }

    /// <summary>Starts an idle process on this console under another argv[0].</summary>
    /// <param name="name">The argv[0] to show.</param>
    /// <param name="path">The working directory to show; this process's own when null.</param>
    /// <returns>What keeps it running: it ends when this is disposed or this process ends.</returns>
    private static IDisposable StartStandIn(string name, string path)
    {
        var input = new AnonymousPipeServerStream(PipeDirection.Out, HandleInheritability.Inheritable);
        using (var output = new AnonymousPipeServerStream(PipeDirection.In, HandleInheritability.Inheritable))
        {
            var write = output.ClientSafePipeHandle.DangerousGetHandle();
            var startup = new StartupInfo
            {
                Size = Marshal.SizeOf<StartupInfo>(),
                Flags = UseStdHandles,
                Input = input.ClientSafePipeHandle.DangerousGetHandle(),
                Output = write,
                Error = write,
            };
            // sort.exe waits for the end of its input, which never comes while the pipe is open.
            ProcessInformation process;
            if (!CreateProcessW(Path.Combine(Environment.SystemDirectory, "sort.exe"),
                    new StringBuilder("\"" + name + "\""), IntPtr.Zero, IntPtr.Zero, true,
                    NewProcessGroup, IntPtr.Zero, path, ref startup, out process))
            {
                input.Dispose();
                throw new Win32Exception();
            }
            CloseHandle(process.Thread);
            CloseHandle(process.Process);
        }
        input.DisposeLocalCopyOfClientHandle();
        return input;
    }

    /// <summary>TH32CS_SNAPPROCESS: include all processes in a snapshot.</summary>
    private const uint SnapProcess = 0x2;

    /// <summary>STARTF_USESTDHANDLES: use the standard handles in <see cref="StartupInfo"/>.</summary>
    private const int UseStdHandles = 0x100;

    /// <summary>CREATE_NEW_PROCESS_GROUP: keep Ctrl+C from ending the process.</summary>
    private const uint NewProcessGroup = 0x200;

    /// <summary>PROCESSENTRY32W: a process in a snapshot.</summary>
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct ProcessEntry
    {
        /// <summary>Size of this structure.</summary>
        public uint Size;
        /// <summary>Unused.</summary>
        public uint Usage;
        /// <summary>The process ID.</summary>
        public uint Id;
        /// <summary>Unused.</summary>
        public IntPtr HeapId;
        /// <summary>Unused.</summary>
        public uint ModuleId;
        /// <summary>Number of threads.</summary>
        public uint Threads;
        /// <summary>The ID of the process that started it.</summary>
        public uint ParentId;
        /// <summary>Base priority of its threads.</summary>
        public int Priority;
        /// <summary>Unused.</summary>
        public uint Flags;
        /// <summary>File name of the executable.</summary>
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 260)]
        public string Name;
    }

    /// <summary>STARTUPINFOW: how a new process starts.</summary>
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct StartupInfo
    {
        /// <summary>Size of this structure.</summary>
        public int Size;
        /// <summary>Reserved, desktop and title; unused.</summary>
        public string Reserved, Desktop, Title;
        /// <summary>Window and buffer geometry; unused.</summary>
        public int X, Y, Width, Height, Columns, Rows, Fill;
        /// <summary>Which of the other fields count.</summary>
        public int Flags;
        /// <summary>Window state and reserved size; unused.</summary>
        public short ShowWindow, ReservedSize;
        /// <summary>Reserved; unused.</summary>
        public IntPtr ReservedData;
        /// <summary>The standard handles.</summary>
        public IntPtr Input, Output, Error;
    }

    /// <summary>PROCESS_INFORMATION: a started process.</summary>
    [StructLayout(LayoutKind.Sequential)]
    private struct ProcessInformation
    {
        /// <summary>Handles to the process and its main thread.</summary>
        public IntPtr Process, Thread;
        /// <summary>IDs of the process and its main thread.</summary>
        public int ProcessId, ThreadId;
    }

    /// <summary>Lists the processes on the caller's console.</summary>
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern uint GetConsoleProcessList([Out] uint[] ids, uint count);

    /// <summary>Takes a snapshot of the system.</summary>
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern IntPtr CreateToolhelp32Snapshot(uint flags, uint processId);

    /// <summary>Reads the first process of a snapshot.</summary>
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern bool Process32FirstW(IntPtr snapshot, ref ProcessEntry entry);

    /// <summary>Reads the next process of a snapshot.</summary>
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern bool Process32NextW(IntPtr snapshot, ref ProcessEntry entry);

    /// <summary>Closes a handle.</summary>
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool CloseHandle(IntPtr handle);

    /// <summary>Starts a process whose argv[0] can differ from its executable.</summary>
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern bool CreateProcessW(string application, StringBuilder commandLine,
        IntPtr processAttributes, IntPtr threadAttributes, bool inheritHandles, uint flags,
        IntPtr environment, string directory, ref StartupInfo startup, out ProcessInformation process);
}
