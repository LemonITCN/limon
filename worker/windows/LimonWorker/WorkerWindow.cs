using System.Diagnostics;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Threading;

namespace Limon;

/// <summary>
/// Limon Worker 主窗口（docs/client-dev.md）：加入服务器、连接状态、登录时启动（install-service 计划任务）、本机权限上限、本机 MCP、查看日志、退出服务器。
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
        IsVisibleChanged += (_, _) => timer.Interval = TimeSpan.FromMilliseconds(IsVisible ? 3000 : 15000);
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
        tray.Text = "Limon Worker：" + (status?.Summary ?? "");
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
        }
        catch (Exception e) { error = e.Message; }
        finally { refreshing = false; }
        UpdateTrayMenu();
        if (IsVisible) Render();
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
            "p", status.LocalMaxPermission, "sp", status.ServerMaxPermission, "n", status.Name, "m", Json.A(status.Mcp), "pc", status.PendingChanges))) + "|" + error + "|" + busy;
        if (!force && shape == lastShape) return;
        lastShape = shape;
        col.Children.Clear();
        var logo = new Image { Source = AppIcon.Image, Width = 40, Height = 40 };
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
