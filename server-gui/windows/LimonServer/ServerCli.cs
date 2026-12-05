using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.ServiceProcess;
using System.Text;
using Microsoft.Win32;

namespace Limon;

/// <summary>界面自己的设置（%LOCALAPPDATA%\Limon\server-gui\settings.json）</summary>
internal sealed class ServerGuiSettings
{
    public int Port = 8443;
    public string PublicHost = "";
    /// <summary>打开应用时自动在前台启动服务器</summary>
    public bool AutoRun;
    /// <summary>装成系统服务后从安装命令的输出里记下的地址（服务的数据目录只有管理员能读）</summary>
    public string ServiceAddress = "", ServiceSetupUrl = "";

    public static string Dir => IOPath.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Limon", "server-gui");
    private static string FilePath => IOPath.Combine(Dir, "settings.json");

    public static ServerGuiSettings Load()
    {
        var s = new ServerGuiSettings();
        try
        {
            if (Json.Parse(File.ReadAllText(FilePath)) is JObj o)
            {
                s.Port = o.Int("port", 8443);
                s.PublicHost = o.Str("public_host");
                s.AutoRun = o.Bool("auto_run");
                s.ServiceAddress = o.Str("service_address");
                s.ServiceSetupUrl = o.Str("service_setup_url");
            }
        }
        catch { }
        return s;
    }

    public void Save()
    {
        try
        {
            Directory.CreateDirectory(Dir);
            File.WriteAllText(FilePath, Json.Pretty(Json.O("port", Port, "public_host", PublicHost, "auto_run", AutoRun, "service_address", ServiceAddress, "service_setup_url", ServiceSetupUrl)));
        }
        catch (Exception e) { Log.Error("保存设置失败：" + e.Message); }
    }
}

/// <summary>调用同目录的 limon-server.exe：前台子进程、系统服务（提权）、读运行信息</summary>
internal static class ServerCli
{
    public const string ServiceName = "LimonServer";

    public static string Exe => IOPath.Combine(AppDomain.CurrentDomain.BaseDirectory, "limon-server.exe");

    /// <summary>前台运行的数据目录（用户目录，不需要管理员）</summary>
    public static string DataDir => IOPath.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Limon", "server");

    // ---------- 系统服务 ----------

    /// <summary>服务状态：null 没安装</summary>
    public static ServiceControllerStatus? ServiceStatus()
    {
        try
        {
            using var sc = new ServiceController(ServiceName);
            return sc.Status;
        }
        catch { return null; }
    }

    public static string ServiceStatusText(ServiceControllerStatus? s) => s switch
    {
        null => "未安装",
        ServiceControllerStatus.Running => "运行中",
        ServiceControllerStatus.Stopped => "已停止",
        ServiceControllerStatus.StartPending => "正在启动",
        ServiceControllerStatus.StopPending => "正在停止",
        _ => s.ToString()!,
    };

    public static Task<ProcResult> Elevated(params string[] args) => Proc.RunElevated(Exe, args, 180_000);

    // ---------- 登录时打开界面（HKCU Run） ----------

    private const string RunKey = @"Software\Microsoft\Windows\CurrentVersion\Run";
    private const string RunName = "Limon Server";

    public static bool LoginStartEnabled
    {
        get
        {
            try
            {
                using var k = Registry.CurrentUser.OpenSubKey(RunKey);
                return k?.GetValue(RunName) is string;
            }
            catch { return false; }
        }
        set
        {
            try
            {
                using var k = Registry.CurrentUser.CreateSubKey(RunKey);
                if (value) k.SetValue(RunName, Proc.Quote(System.Reflection.Assembly.GetEntryAssembly()!.Location) + " --hidden");
                else k.DeleteValue(RunName, false);
            }
            catch (Exception e) { Log.Error("设置登录时打开失败：" + e.Message); }
        }
    }
}

/// <summary>
/// 前台运行的服务器子进程：隐藏控制台，读输出；放进「关闭即结束」的作业对象，界面意外退出时服务器跟着退出。
/// 停止时先发 Ctrl+C（服务器优雅关闭），8 秒内没退出再结束进程。
/// </summary>
internal sealed class ServerProcess
{
    private Process? p;
    private IntPtr job;
    private readonly object logLock = new();
    private readonly LinkedList<string> lines = new();
    public event Action<string>? Line;
    public event Action<int>? Exited;
    public DateTime StartedAt;

    public bool Running => p is { HasExited: false };

    public int? Pid => Running ? p!.Id : null;

    public string LogText
    {
        get
        {
            lock (logLock) return string.Join(Environment.NewLine, lines);
        }
    }

    public void Start(int port, string publicHost)
    {
        if (Running) return;
        var psi = new ProcessStartInfo(ServerCli.Exe, Proc.Join(ServerText.RunArgs(ServerCli.DataDir, port, publicHost)))
        {
            UseShellExecute = false, CreateNoWindow = true, RedirectStandardOutput = true, RedirectStandardError = true, RedirectStandardInput = true,
            StandardOutputEncoding = Encoding.UTF8, StandardErrorEncoding = Encoding.UTF8, WorkingDirectory = AppDomain.CurrentDomain.BaseDirectory,
        };
        psi.EnvironmentVariables["NO_COLOR"] = "1";
        Directory.CreateDirectory(ServerCli.DataDir);
        StartedAt = DateTime.UtcNow;
        var proc = new Process { StartInfo = psi, EnableRaisingEvents = true };
        proc.OutputDataReceived += (_, e) => Add(e.Data);
        proc.ErrorDataReceived += (_, e) => Add(e.Data);
        proc.Exited += (_, _) =>
        {
            var code = 0;
            try { code = proc.ExitCode; } catch { }
            Ui.Post(() => Exited?.Invoke(code));
        };
        proc.Start();
        proc.BeginOutputReadLine();
        proc.BeginErrorReadLine();
        p = proc;
        AddToJob(proc);
        Add($"—— 已启动（进程 {proc.Id}）——");
    }

    private void Add(string? s)
    {
        if (s == null) return;
        s = ServerText.StripAnsi(s);
        lock (logLock)
        {
            lines.AddLast(s);
            while (lines.Count > 500) lines.RemoveFirst();
        }
        Ui.Post(() => Line?.Invoke(s));
    }

    public async Task Stop()
    {
        var proc = p;
        if (proc == null || proc.HasExited) return;
        Add("—— 正在停止 ——");
        var sent = await Task.Run(() => SendCtrlC(proc.Id));
        var exited = await Task.Run(() => proc.WaitForExit(sent ? 8000 : 0));
        if (!exited)
        {
            try { proc.Kill(); } catch { }
            await Task.Run(() => proc.WaitForExit(3000));
        }
    }

    // ---------- Ctrl+C：挂到子进程的（隐藏）控制台上发事件 ----------

    [DllImport("kernel32.dll", SetLastError = true)] private static extern bool AttachConsole(uint pid);
    [DllImport("kernel32.dll", SetLastError = true)] private static extern bool FreeConsole();
    [DllImport("kernel32.dll", SetLastError = true)] private static extern bool GenerateConsoleCtrlEvent(uint ev, uint group);
    [DllImport("kernel32.dll", SetLastError = true)] private static extern bool SetConsoleCtrlHandler(IntPtr handler, bool add);

    private static readonly object ConsoleLock = new();

    private static bool SendCtrlC(int pid)
    {
        lock (ConsoleLock)
        {
            FreeConsole();
            if (!AttachConsole((uint)pid)) return false;
            SetConsoleCtrlHandler(IntPtr.Zero, true);
            try { return GenerateConsoleCtrlEvent(0, 0); }
            finally
            {
                Thread.Sleep(200);
                FreeConsole();
                SetConsoleCtrlHandler(IntPtr.Zero, false);
            }
        }
    }

    // ---------- 作业对象 ----------

    [StructLayout(LayoutKind.Sequential)]
    private struct BasicLimit
    {
        public long PerProcessUserTimeLimit, PerJobUserTimeLimit;
        public uint LimitFlags;
        public UIntPtr MinimumWorkingSetSize, MaximumWorkingSetSize;
        public uint ActiveProcessLimit;
        public UIntPtr Affinity;
        public uint PriorityClass, SchedulingClass;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct IoCounters
    {
        public ulong ReadOperationCount, WriteOperationCount, OtherOperationCount, ReadTransferCount, WriteTransferCount, OtherTransferCount;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct ExtendedLimit
    {
        public BasicLimit Basic;
        public IoCounters Io;
        public UIntPtr ProcessMemoryLimit, JobMemoryLimit, PeakProcessMemoryUsed, PeakJobMemoryUsed;
    }

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] private static extern IntPtr CreateJobObject(IntPtr attrs, string? name);
    [DllImport("kernel32.dll")] private static extern bool SetInformationJobObject(IntPtr job, int cls, ref ExtendedLimit info, uint len);
    [DllImport("kernel32.dll")] private static extern bool AssignProcessToJobObject(IntPtr job, IntPtr process);

    private void AddToJob(Process proc)
    {
        try
        {
            if (job == IntPtr.Zero)
            {
                job = CreateJobObject(IntPtr.Zero, null);
                var info = new ExtendedLimit { Basic = new BasicLimit { LimitFlags = 0x2000 } }; // JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE
                SetInformationJobObject(job, 9, ref info, (uint)Marshal.SizeOf<ExtendedLimit>());
            }
            AssignProcessToJobObject(job, proc.Handle);
        }
        catch (Exception e) { Log.Error("作业对象设置失败：" + e.Message); }
    }
}
