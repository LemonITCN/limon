using System.Diagnostics;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Threading;

namespace Limon;

/// <summary>
/// Limon Worker 主窗口（docs/client-dev.md）：加入服务器、连接状态、登录时启动（install-service 计划任务）、本机权限上限、本机 MCP、版本与升级（docs/worker-update.md）、查看日志、退出服务器。
/// 关闭窗口留在托盘；托盘菜单「退出」才退出界面（worker 服务照常在后台运行）。
/// </summary>
internal sealed class WorkerWindow : Window
{
    public static bool Quitting;
    private readonly Tray tray;
    private readonly StackPanel col = new();
    private readonly DispatcherTimer timer;
    private WorkerStatus? status;
    private string? error;
    private bool busy, refreshing;
    private string lastShape = "";
    private List<JObj>? mcpFull;
    /// <summary>内置浏览器设置（控制接口 GET /browser）；服务没运行或取不到时为 null</summary>
    private JObj? browser;
    /// <summary>启动后读过数据目录里的 update-done.json 没有（只读一次）</summary>
    private bool doneMarkerChecked;

    public WorkerWindow(bool startHidden)
    {
        Title = "Limon Worker";
        Width = 560;
        Height = 720;
        MinWidth = 440;
        MinHeight = 420;
        WindowStartupLocation = WindowStartupLocation.CenterScreen;
        Th.Setup(this);
        if (AppIcon.Image is { } ic) Icon = ic;
        Content = K.Scroll(new Border { Child = col, Margin = new Thickness(22, 18, 22, 22) });
        col.Children.Add(K.Spinner(20));
        tray = new Tray("Limon Worker", AppIcon.TrayIcon(IOPath.Combine(AppDomain.CurrentDomain.BaseDirectory, "Resources", "limon-worker.ico")), ShowFromTray);
        UpdateTrayMenu();
        Closing += (_, e) =>
        {
            if (Quitting) return;
            e.Cancel = true;
            Hide();
        };
        Th.Changed += () =>
        {
            Th.Setup(this);
            lastShape = "";
            Render();
        };
        timer = Ui.Every(3000, () => Ui.Run(Refresh));
        IsVisibleChanged += (_, _) => UpdateInterval();
        Ui.Run(Refresh);
        if (!startHidden) Show();
    }

    public void ShowFromTray()
    {
        Show();
        if (WindowState == WindowState.Minimized) WindowState = WindowState.Normal;
        Activate();
        Ui.Run(Refresh);
    }

    private void Quit()
    {
        Quitting = true;
        tray.Dispose();
        Application.Current.Shutdown();
    }

    /// <summary>刷新间隔：窗口开着 3 秒、在托盘 15 秒；正在检查、下载、升级时 1 秒 / 3 秒</summary>
    private void UpdateInterval()
    {
        var fast = status?.UpdateBusy == true;
        var ms = IsVisible ? (fast ? 1000 : 3000) : (fast ? 3000 : 15000);
        if (timer.Interval.TotalMilliseconds != ms) timer.Interval = TimeSpan.FromMilliseconds(ms);
    }

    private void UpdateTrayMenu()
    {
        var items = new List<(string, Action?)>
        {
            ("打开 Limon Worker", ShowFromTray),
            ("-", null),
            (status?.Summary ?? "正在读取状态…", null),
        };
        if (status is { Joined: true, Service: not null }) items.Add(("重启服务", () => Do(WorkerCli.RestartService, "已重启服务")));
        items.Add(("-", null));
        items.Add(("退出界面（服务继续运行）", Quit));
        tray.SetMenu(items);
        tray.Text = "Limon Worker：" + (status?.Summary ?? "") + (status?.HasNewVersion == true ? " · 有新版本 " + status.Latest : "");
    }

    private async Task Refresh()
    {
        if (refreshing || busy) return;
        refreshing = true;
        try
        {
            if (!System.IO.File.Exists(WorkerCli.Exe)) throw new Exception("找不到 limon-worker.exe，请重新安装 Limon Worker");
            status = await WorkerCli.Status();
            error = null;
            if (!doneMarkerChecked)
            {
                doneMarkerChecked = true;
                NotifyUpgraded(status.DataDir);
            }
            browser = null;
            if (status.Joined && status.Running)
            {
                try { browser = await WorkerCli.Browser(status.DataDir); }
                catch { }
            }
        }
        catch (Exception e) { error = e.Message; }
        finally { refreshing = false; }
        UpdateTrayMenu();
        UpdateInterval();
        if (IsVisible) Render();
    }

    /// <summary>升级换完后 worker 写下 update-done.json（{from, to, at}）并在后台重开界面：读到就发托盘通知，然后删掉</summary>
    private void NotifyUpgraded(string dataDir)
    {
        if (dataDir.Length == 0) return;
        var p = IOPath.Combine(dataDir, "update-done.json");
        try
        {
            if (!System.IO.File.Exists(p)) return;
            var to = Json.TryParse(System.IO.File.ReadAllText(p), out var v) && v is JObj o ? o.Str("to") : "";
            System.IO.File.Delete(p);
            if (to.Length > 0) tray.Notify("Limon Worker", "Limon Worker 已升级到 " + to);
        }
        catch (Exception e) { Log.Error("读取 update-done.json 失败：" + e.Message); }
    }

    /// <summary>执行一个命令，完成后刷新；出错弹框</summary>
    private void Do(Func<Task<string>> action, string? done = null) => Ui.Run(async () =>
    {
        busy = true;
        Render(force: true);
        try
        {
            await action();
            if (done != null) tray.Notify("Limon Worker", done);
        }
        catch (Exception e) { Dialog.Info("操作失败", e.Message, this); }
        finally
        {
            busy = false;
            mcpFull = null;
            lastShape = "";
        }
        await Refresh();
    });

    private void Render(bool force = false)
    {
        // 状态没变时不重建（避免每 3 秒打断输入）
        var shape = (status == null ? "" : Json.Stringify(Json.O("j", status.Joined, "s", status.Service, "r", status.Running, "c", status.Connected, "e", status.LastError,
            "p", status.LocalMaxPermission, "sp", status.ServerMaxPermission, "n", status.Name, "m", Json.A(status.Mcp), "pc", status.PendingChanges, "b", browser,
            "au", status.AutoUpdate, "u", status.Update, "w", Working(status)))) + "|" + error + "|" + busy;
        if (!force && shape == lastShape) return;
        lastShape = shape;
        col.Children.Clear();
        var logo = Mascot.Image(44);
        col.Children.Add(K.Bar(logo, K.Col(2, K.Title("Limon Worker", 18), K.Muted("版本 " + (status?.Version ?? ""), 12)), busy ? K.Spinner(18) : null, 12));
        if (error != null)
        {
            col.Children.Add(K.Margin(K.ErrorBar(error), 0, 16, 0, 0));
            return;
        }
        if (status == null) return;
        if (!status.Joined)
        {
            col.Children.Add(K.Margin(JoinForm(), 0, 18, 0, 0));
            return;
        }

        var connColor = status.Connected ? Th.Success : status.Running ? Th.Warning : Th.Text3;
        var autoStart = K.Switch(status.Service != null, on => Do(on ? WorkerCli.InstallService : WorkerCli.UninstallService, on ? "已设为登录时启动" : "已取消登录时启动"));
        autoStart.IsEnabled = !busy && status.Service != "system";
        col.Children.Add(K.Margin(K.Section("状态",
            K.SettingRow("连接", K.Row(6, K.Dot(connColor, 8), K.Text(status.Summary, 13.5, Th.Text2, wrap: true))),
            K.SettingRow("名字", K.Text(status.Name, 13.5, Th.Text2)),
            K.Margin(K.Col(4, K.Text("服务器"), K.Selectable(status.Server, 12, mono: true)), 14, 10, 14, 10),
            K.SettingRow("登录时启动", autoStart, status.Service == "system"
                ? "已装成开机自启的无头服务（SYSTEM），要改请用管理员命令行 limon-worker uninstall-service"
                : "装成当前用户登录后运行的计划任务（能截屏、操作鼠标键盘）；关闭后 worker 不在后台运行"),
            K.SettingRow("图形会话", K.Text(status.HasGui ? "有" : "没有（不能截屏和操作鼠标键盘）", 13.5, Th.Text2))), 0, 18, 0, 0));

        var perms = new[] { "full", "confirm", "readonly" };
        var permCtl = K.Segmented(new[] { "完全信任", "危险操作需确认", "只读" }, Math.Max(0, Array.IndexOf(perms, status.LocalMaxPermission)), i => Do(() => WorkerCli.SetPermission(perms[i])));
        permCtl.IsEnabled = !busy;
        col.Children.Add(K.Margin(K.Section("权限",
            K.SettingRow("本机最高权限", permCtl, "这台电脑允许 Limon 做到哪一步；与管理员在后台设的上限取更严的一个"),
            status.ServerMaxPermission != null ? K.SettingRow("管理员设的上限", K.Text(PermLabel(status.ServerMaxPermission), 13.5, Th.Text2)) : null), 0, 18, 0, 0));

        col.Children.Add(K.Margin(BrowserSection(), 0, 18, 0, 0));
        col.Children.Add(K.Margin(UpdateSection(), 0, 18, 0, 0));

        // MCP
        var mcpHost = new StackPanel();
        var add = K.Btn("添加", () => EditMcp(null), "secondary", "plus");
        add.IsEnabled = !busy;
        col.Children.Add(K.Margin(K.Bar(null, K.Row(6, K.Text("本机 MCP", 13, Th.Text2, bold: true), status.PendingChanges > 0 ? K.Chip($"{status.PendingChanges} 项待同步") : null), add), 4, 22, 0, 8));
        col.Children.Add(mcpHost);
        RenderMcp(mcpHost);

        var buttons = K.Row(8,
            K.Btn("查看日志", ShowLogs, "secondary", "fileText"),
            status.Service != null ? K.Btn("重启服务", () => Do(WorkerCli.RestartService, "已重启服务"), "secondary", "refresh") : null,
            K.Btn("打开数据目录", () => Ui.OpenUrl(status.DataDir), "ghost", "folder"));
        col.Children.Add(K.Margin(buttons, 0, 22, 0, 0));
        var leave = K.Btn("退出服务器", () =>
        {
            if (Dialog.Confirm("退出服务器", "退出后这台电脑不再接受 Limon 的指令，本地凭据会清除，要重新用注册码加入。", "退出服务器", danger: true, owner: this))
                Do(WorkerCli.Leave, "已退出服务器");
        }, "danger", "logout");
        leave.HorizontalAlignment = HorizontalAlignment.Left;
        col.Children.Add(K.Margin(leave, 0, 12, 0, 0));
    }

    /// <summary>「浏览器」一节（docs/worker-browser.md）：允许 AI 使用、显示窗口、内核、一直允许的网站、清除数据；都走本机控制接口</summary>
    private FrameworkElement BrowserSection()
    {
        if (browser == null) return K.Section("浏览器", K.SettingRow("浏览器", K.Text("worker 服务没有运行", 13.5, Th.Text2)));
        var dataDir = status!.DataDir;
        var st = browser.ObjOrEmpty("status");
        var enabled = K.Switch(st.Bool("enabled"), on => Do(async () =>
        {
            await WorkerCli.BrowserSet(dataDir, Json.O("enabled", on));
            return "";
        }));
        enabled.IsEnabled = !busy;
        var headed = K.Switch(st.Bool("headed"), on => Do(async () =>
        {
            await WorkerCli.BrowserSet(dataDir, Json.O("headed", on));
            return "";
        }));
        headed.IsEnabled = !busy && st.Bool("can_show");
        var sites = new StackPanel();
        var list = browser.Strs("always_sites");
        if (list.Count == 0) sites.Children.Add(K.SettingRow("一直允许的网站", K.Text("无", 13.5, Th.Text2)));
        else
        {
            sites.Children.Add(K.Margin(K.Muted("一直允许的网站", 12), 14, 10, 14, 4));
            foreach (var site in list)
            {
                var del = K.IconBtn("trash", "删除", () => Do(async () =>
                {
                    await WorkerCli.BrowserRemoveSite(dataDir, site);
                    return "";
                }), 15);
                del.IsEnabled = !busy;
                var row = K.Bar(K.Text(site, 13.5), null, del, 8);
                row.Margin = new Thickness(14, 2, 8, 2);
                sites.Children.Add(row);
            }
        }
        var clear = K.Btn("清除", () =>
        {
            if (Dialog.Confirm("清除浏览器数据", "会清掉浏览器里的登录状态，网站需要重新登录。", "清除", danger: true, owner: this))
                Do(async () =>
                {
                    await WorkerCli.BrowserClear(dataDir);
                    return "";
                }, "已清除浏览器数据");
        }, "danger");
        clear.IsEnabled = !busy;
        return K.Section("浏览器",
            K.SettingRow("允许 AI 使用浏览器", enabled),
            K.SettingRow("显示浏览器窗口", headed, "打开后能在这台电脑上看到 AI 操作的浏览器窗口；没有图形会话时不能显示"),
            K.SettingRow("内核", K.Text(st.Str("engine"), 13.5, Th.Text2)),
            sites,
            K.SettingRow("清除浏览器数据", clear));
    }

    /// <summary>正在工作：有正在执行的工具调用，或最近一次调用开始或结束还不到 1 分钟</summary>
    private static bool Working(WorkerStatus s) => s.Running && (s.RunningTools > 0 || s.IdleSecs is not { } idle || idle < 60);

    /// <summary>「版本」一节（docs/worker-update.md 第 4 节）：版本 + 检查更新、有新版本 + 状态 + 立即升级、自动升级开关；检查与升级走本机控制接口 POST /update</summary>
    private FrameworkElement UpdateSection()
    {
        var s = status!;
        var dataDir = s.DataDir;
        var state = s.UpdateState;
        var checking = state is "checking" or "downloading";
        var check = K.Btn(state == "checking" ? "正在检查…" : state == "downloading" ? "正在下载…" : "检查更新", () => Do(async () =>
        {
            await WorkerCli.Update(dataDir, check: true);
            return "";
        }), "secondary", "refresh");
        check.IsEnabled = !busy && !checking && state != "installing";
        UIElement? newRow = null;
        if (s.HasNewVersion)
        {
            string? note = state == "downloading" ? "正在下载…" : s.AutoUpdate && Working(s) ? "空闲后自动升级" : null;
            var now = K.Btn("立即升级", () => Do(async () =>
            {
                await WorkerCli.Update(dataDir, check: false);
                return "";
            }), "primary");
            now.IsEnabled = !busy && state == "ready";
            newRow = K.SettingRow("有新版本 " + s.Latest, now, sub: note);
        }
        else if (state == "installing")
        {
            newRow = K.SettingRow("正在升级…", K.Spinner(16));
        }
        else if (state == "failed")
        {
            var err = s.Update.Str("error");
            newRow = K.Margin(K.ErrorBar((s.Latest.Length > 0 ? "升级失败：" : "检查更新失败：") + err), 14, 10, 14, 10);
        }
        var auto = K.Switch(s.AutoUpdate, on => Do(() => WorkerCli.SetAutoUpdate(on)));
        auto.IsEnabled = !busy;
        return K.Section("版本",
            K.SettingRow("版本 " + s.Version, check),
            newRow,
            K.SettingRow("自动升级", auto, "空闲超过 1 分钟时自动换上新版本；关掉后有新版本时要点「立即升级」"));
    }

    private static string PermLabel(string p) => p switch { "readonly" => "只读", "confirm" => "危险操作需确认", _ => "完全信任" };

    private FrameworkElement JoinForm()
    {
        var code = K.Input("", multiline: true, minLines: 3);
        code.FontFamily = Th.MonoFont;
        code.FontSize = 12.5;
        var name = K.Input();
        var err = new ContentControl();
        Button? btn = null;
        btn = K.Btn("加入", () => Ui.Run(async () =>
        {
            err.Content = null;
            var c = code.Text.Trim();
            if (!c.StartsWith("limon-join:", StringComparison.Ordinal))
            {
                err.Content = K.ErrorBar("注册码以 limon-join: 开头，请从管理后台「Worker → 添加」复制完整的注册码");
                return;
            }
            btn!.IsEnabled = false;
            busy = true;
            try
            {
                await WorkerCli.Join(c, name.Text);
                // 加入后默认装成登录时启动，worker 才会在后台连上服务器
                await WorkerCli.InstallService();
                tray.Notify("Limon Worker", "已加入服务器，并设为登录时启动");
            }
            catch (Exception e) { err.Content = K.ErrorBar(e.Message); }
            finally
            {
                busy = false;
                btn!.IsEnabled = true;
                lastShape = "";
            }
            await Refresh();
        }), "primary");
        btn.HorizontalAlignment = HorizontalAlignment.Left;
        return K.Card(K.Col(14,
            K.Title("加入服务器", 16),
            K.Text("在 Limon 管理后台「Worker → 添加」生成注册码，粘贴到这里。", 13, Th.Text2, wrap: true),
            K.Field("注册码", K.WithPlaceholder(code, "limon-join:…")),
            K.Field("这台电脑在 Limon 里的名字（可不填，默认主机名）", K.WithPlaceholder(name, Environment.MachineName)),
            err, btn), 18);
    }

    private void RenderMcp(StackPanel host)
    {
        var s = status!;
        McpViews.RenderList(host, s.Mcp, !busy, m => EditMcp(m), m =>
        {
            if (Dialog.Confirm("删除 MCP", $"删除「{m.Str("name")}」？", "删除", danger: true, owner: this)) Do(() => WorkerCli.McpRemove(m.Str("id")));
        }, (m, on) => Do(() => WorkerCli.McpEnable(m.Str("id"), on)), m => (m.Str("state"), m.Str("error"), m.Int("tools")));
        if (!s.Running && s.Mcp.Count == 0)
        {
            // 服务没运行时状态里没有 MCP 列表，读本地缓存
            Ui.Run(async () =>
            {
                mcpFull ??= await WorkerCli.McpFull(s.DataDir);
                if (mcpFull.Count == 0) return;
                McpViews.RenderList(host, mcpFull, !busy, m => EditMcp(m), m =>
                {
                    if (Dialog.Confirm("删除 MCP", $"删除「{m.Str("name")}」？", "删除", danger: true, owner: this)) Do(() => WorkerCli.McpRemove(m.Str("id")));
                }, (m, on) => Do(() => WorkerCli.McpEnable(m.Str("id"), on)), m => ("", "", 0));
            });
        }
    }

    private void EditMcp(JObj? summary)
    {
        Ui.Run(async () =>
        {
            JObj? full = null;
            if (summary != null)
            {
                var list = await WorkerCli.McpFull(status!.DataDir);
                full = list.FirstOrDefault(x => x.Str("id") == summary.Str("id")) ?? summary;
            }
            var dataDir = status!.DataDir;
            var saved = McpViews.Edit(full, httpOnly: false, allowTrusted: true, async body =>
            {
                if (full == null) await WorkerCli.McpAdd(body);
                else await WorkerCli.McpUpdate(dataDir, full.Str("id"), body);
            });
            if (saved)
            {
                lastShape = "";
                mcpFull = null;
                await Refresh();
            }
        });
    }

    private void ShowLogs()
    {
        var box = new TextBox
        {
            IsReadOnly = true, FontFamily = Th.MonoFont, FontSize = 12, TextWrapping = TextWrapping.NoWrap,
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto, HorizontalScrollBarVisibility = ScrollBarVisibility.Auto, VerticalContentAlignment = VerticalAlignment.Top,
        };
        var w = new Window { Title = "Limon Worker 日志", Width = 900, Height = 560, Owner = this, WindowStartupLocation = WindowStartupLocation.CenterOwner };
        Th.Setup(w);
        if (AppIcon.Image is { } ic) w.Icon = ic;
        async Task Load()
        {
            try
            {
                var t = await WorkerCli.Logs();
                box.Text = t.Length > 0 ? t : "（还没有日志）";
                box.ScrollToEnd();
            }
            catch (Exception e) { box.Text = e.Message; }
        }
        var bar = K.Row(8, K.Btn("刷新", () => Ui.Run(Load), "secondary", "refresh"),
            K.Btn("打开日志文件", () => Ui.OpenUrl(IOPath.Combine(status?.DataDir ?? "", "worker.log")), "ghost", "externalLink"));
        bar.Margin = new Thickness(0, 0, 0, 10);
        w.Content = new Border { Padding = new Thickness(14), Child = K.Stack(bar, box, null) };
        w.Show();
        Ui.Run(Load);
    }
}
