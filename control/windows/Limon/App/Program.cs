using System.Windows;

namespace Limon;

/// <summary>
/// 入口。同一会话里只开一个：已经在运行（多半是关了窗口在托盘里）时让它显示主窗口，自己退出。
///   Limon.exe --probe   只加载内核打印版本后退出（构建脚本与更新后自检用，不建窗口）
/// </summary>
internal static class Program
{
    [STAThread]
    private static int Main(string[] args)
    {
        if (Array.IndexOf(args, "--probe") >= 0) return Probe();
        AppInfo.EnsureDirs();
        Log.Init(IOPath.Combine(AppInfo.LocalDir, "ui.log"));
        AppDomain.CurrentDomain.UnhandledException += (_, e) => Log.Error("未处理的异常：" + e.ExceptionObject);
        TaskScheduler.UnobservedTaskException += (_, e) =>
        {
            Log.Error("未观察的任务异常：" + e.Exception);
            e.SetObserved();
        };
        var single = SingleInstance.Acquire("cn.lemonit.limon.control");
        if (single == null) return 0;
        Log.Info($"Limon {AppInfo.Version} 启动，内核 {CoreVersion()}");
        var app = new Application { ShutdownMode = ShutdownMode.OnExplicitShutdown };
        app.SessionEnding += (_, _) => MainWindow.Quitting = true;
        app.DispatcherUnhandledException += (_, e) =>
        {
            Log.Error("界面线程未处理的异常：" + e.Exception);
            MainWindow.Instance?.ShowToast("出错了：" + e.Exception.Message);
            e.Handled = true;
        };
        Settings.Shared.Load();
        Styles.Install(app);
        Th.Apply(Settings.Shared.Appearance);
        Th.WatchSystem();
        var w = new MainWindow();
        single.OnShowRequested(() => w.Dispatcher.BeginInvoke(new Action(w.ShowFromTray)));
        w.Show();
        w.Start();
        var code = app.Run();
        single.Dispose();
        return code;
    }

    private static string CoreVersion()
    {
        try { return LimonClientMethods.CoreVersion(); }
        catch (Exception e) { return "加载失败（" + (e.InnerException ?? e).Message + "）"; }
    }

    private static int Probe()
    {
        try
        {
            Console.WriteLine("limon-control " + AppInfo.Version + " core " + LimonClientMethods.CoreVersion());
            return 0;
        }
        catch (Exception e)
        {
            Console.Error.WriteLine((e.InnerException ?? e).Message);
            return 3;
        }
    }
}
