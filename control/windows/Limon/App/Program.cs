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
        if (Array.IndexOf(args, "--selftest") >= 0) return SelfTest();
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

    /// <summary>--selftest：不开窗口，检查控件模板能解析、全部图标路径能解析、柠檬宝宝图片能加载、内核能加载（构建后在 Windows 上跑）</summary>
    private static int SelfTest()
    {
        var bad = new List<string>();
        var app = new Application();
        Styles.Install(app);
        if (Styles.LoadError != null) bad.Add("控件模板：" + Styles.LoadError);
        foreach (var n in Icons.AllNames)
        {
            try { Icons.Get(n); } catch (Exception e) { bad.Add($"图标 {n}：{e.Message}"); }
        }
        foreach (var n in AgentStyle.IconNames)
        {
            try { AgentStyle.Geometry(n); } catch (Exception e) { bad.Add($"智能体图标 {n}：{e.Message}"); }
        }
        foreach (var n in new[] { "paperclip", "upload", "hard-drive", "house", "folder-up", "file", "arrow-left", "eye-off" })
        {
            try { AgentStyle.Geometry(n); } catch (Exception e) { bad.Add($"图标 {n}：{e.Message}"); }
        }
        // 吉祥物柠檬宝宝：每个尺寸的 PNG 都在且能解码成对应像素
        foreach (var px in Mascot.Sizes)
        {
            try
            {
                var b = Mascot.Decode(px);
                if (b.PixelWidth != px || b.PixelHeight != px) bad.Add($"柠檬宝宝 {px}：尺寸是 {b.PixelWidth}×{b.PixelHeight}");
            }
            catch (Exception e) { bad.Add($"柠檬宝宝 {px}（{Mascot.FilePath(px)}）：{e.Message}"); }
        }
        // 内置浏览器的注入脚本（control/shared/browser/agent.js，嵌入资源）
        try
        {
            if (!BrowserPanel.AgentScript.Contains("__limonAgent")) bad.Add("内置浏览器注入脚本内容不对");
        }
        catch (Exception e) { bad.Add("内置浏览器注入脚本：" + e.Message); }
        try { LimonClientMethods.CoreVersion(); } catch (Exception e) { bad.Add("内核：" + (e.InnerException ?? e).Message); }
        foreach (var b in bad) Console.Error.WriteLine(b);
        Console.WriteLine(bad.Count == 0 ? "selftest ok" : $"selftest 失败 {bad.Count} 项");
        return bad.Count == 0 ? 0 : 1;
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
