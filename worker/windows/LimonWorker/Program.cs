using System.Windows;

namespace Limon;

/// <summary>
/// Limon Worker 有头版入口。同一会话只开一个（再次打开时显示已有的窗口）。
///   LimonWorker.exe --hidden   只在托盘运行，不打开窗口
/// </summary>
internal static class Program
{
    [STAThread]
    private static int Main(string[] args)
    {
        var dir = IOPath.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Limon", "worker-gui");
        try { System.IO.Directory.CreateDirectory(dir); } catch { }
        Log.Init(IOPath.Combine(dir, "ui.log"));
        AppDomain.CurrentDomain.UnhandledException += (_, e) => Log.Error("未处理的异常：" + e.ExceptionObject);
        var single = SingleInstance.Acquire("cn.lemonit.limon.worker.gui");
        if (single == null) return 0;
        var app = new Application { ShutdownMode = ShutdownMode.OnExplicitShutdown };
        app.SessionEnding += (_, _) => WorkerWindow.Quitting = true;
        app.DispatcherUnhandledException += (_, e) =>
        {
            Log.Error("界面线程未处理的异常：" + e.Exception);
            e.Handled = true;
        };
        Styles.Install(app);
        Th.Apply("system");
        Th.WatchSystem();
        var w = new WorkerWindow(Array.IndexOf(args, "--hidden") >= 0);
        Dialog.DefaultOwner = w;
        single.OnShowRequested(() => w.Dispatcher.BeginInvoke(new Action(w.ShowFromTray)));
        var code = app.Run();
        single.Dispose();
        return code;
    }
}
