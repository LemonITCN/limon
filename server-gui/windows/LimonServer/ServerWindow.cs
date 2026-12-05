using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.ServiceProcess;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Threading;

namespace Limon;

/// <summary>
/// Limon Server 主窗口（docs/client-dev.md）：运行状态、启动 / 停止、端口与对外地址、客户端地址（可复制）与初始化网址、打开管理网页、
/// 装成系统服务 / 卸载（UAC 提权）。关闭窗口留在托盘（后台运行），托盘菜单「退出」才退出（前台运行的服务器一起停止）。
/// </summary>
internal sealed class ServerWindow : Window
{
    public static bool Quitting;
    private readonly ServerGuiSettings settings = ServerGuiSettings.Load();
    private readonly ServerProcess server = new();
    private readonly Tray tray;
    private readonly StackPanel col = new();
    private readonly TextBox log = new()
    {
        IsReadOnly = true, FontFamily = Th.MonoFont, FontSize = 11.5, TextWrapping = TextWrapping.NoWrap, Height = 220,
        VerticalScrollBarVisibility = ScrollBarVisibility.Auto, HorizontalScrollBarVisibility = ScrollBarVisibility.Auto, VerticalContentAlignment = VerticalAlignment.Top,
    };
    private readonly DispatcherTimer timer;
    private JObj? runInfo;
    private ServiceControllerStatus? svc;
    private bool busy;
    private string version = "";
    private string lastShape = "";

    public ServerWindow(bool startHidden)
    {
        Title = "Limon Server";
        Width = 620;
        Height = 780;
        MinWidth = 480;
        MinHeight = 480;
        WindowStartupLocation = WindowStartupLocation.CenterScreen;
        Th.Setup(this);
        if (AppIcon.Image is { } ic) Icon = ic;
        Content = K.Scroll(new Border { Child = col, Margin = new Thickness(22, 18, 22, 22) });
        tray = new Tray("Limon Server", AppIcon.TrayIcon(IOPath.Combine(AppDomain.CurrentDomain.BaseDirectory, "Resources", "limon-server.ico")), ShowFromTray);
        Closing += (_, e) =>
        {
            if (Quitting) return;
            e.Cancel = true;
            Hide();
            if (server.Running) tray.Notify("Limon Server", "服务器在后台继续运行，从托盘图标打开窗口或退出。");
        };
        Th.Changed += () =>
        {
            Th.Setup(this);
            lastShape = "";
            Render();
        };
        server.Line += l =>
        {
            log.AppendText((log.Text.Length > 0 ? Environment.NewLine : "") + l);
            if (log.LineCount > 600) log.Text = server.LogText;
            log.ScrollToEnd();
        };
        server.Exited += code =>
        {
            if (!Quitting && !stopping) tray.Notify("Limon Server", $"服务器已退出（退出码 {code}），请查看日志", error: true);
            stopping = false;
            Refresh();
        };
        timer = Ui.Every(2000, Refresh);
        Ui.Run(async () =>
        {
            var r = await Proc.Run(ServerCli.Exe, new[] { "version" }, 10_000);
            version = r.Ok ? r.Out.Trim().Split(' ').Last() : "";
            lastShape = "";
            Render();
        });
        Refresh();
        if (settings.AutoRun && svc != ServiceControllerStatus.Running) StartServer();
        if (!startHidden) Show();
    }

    private bool stopping;

    public void ShowFromTray()
    {
        Show();
        if (WindowState == WindowState.Minimized) WindowState = WindowState.Normal;
        Activate();
    }

    private void Quit()
    {
        if (server.Running && !Dialog.Confirm("退出 Limon Server", "退出后，在本应用里运行的服务器也会停止。装成系统服务的不受影响。", "退出", owner: IsVisible ? this : null)) return;
        Ui.Run(async () =>
        {
            Quitting = true;
            stopping = true;
            await server.Stop();
            tray.Dispose();
            Application.Current.Shutdown();
        });
    }

    private void Refresh()
    {
        svc = ServerCli.ServiceStatus();
        runInfo = server.Running ? ServerText.ReadRunInfo(ServerCli.DataDir) : null;
        // 只认这次启动写的运行信息
        if (runInfo != null && runInfo.Long("started_at") < new DateTimeOffset(server.StartedAt).ToUnixTimeMilliseconds() - 5000) runInfo = null;
        // 系统服务在运行：地址与初始化网址从 limon-server status --json 取（每 10 秒一次）
        if (svc == ServiceControllerStatus.Running && !server.Running && !statusLoading && (DateTime.UtcNow - statusAt).TotalSeconds > 10)
        {
            statusLoading = true;
            Ui.Run(async () =>
            {
                try { svcStatus = await ServerCli.StatusJson(); }
                finally
                {
                    statusLoading = false;
                    statusAt = DateTime.UtcNow;
                }
                UpdateTray();
                Render();
            });
        }
        if (svc != ServiceControllerStatus.Running) svcStatus = null;
        UpdateTray();
        Render();
    }

    private ServerText.Status? svcStatus;
    private bool statusLoading;
    private DateTime statusAt = DateTime.MinValue;

    private string Address => server.Running ? runInfo?.Str("address") ?? "" : svc == ServiceControllerStatus.Running ? svcStatus?.Address ?? "" : "";

    private string SetupUrl => server.Running ? runInfo?.Str("setup_url") ?? "" : svc == ServiceControllerStatus.Running ? svcStatus?.SetupUrl ?? "" : "";

    private string StateText => server.Running ? (runInfo == null ? "正在启动…" : "运行中（在本应用里）") : svc switch
    {
        ServiceControllerStatus.Running => "运行中（系统服务）",
        ServiceControllerStatus.StartPending => "系统服务正在启动",
        _ => "已停止",
    };

    private void UpdateTray()
    {
        var running = server.Running || svc == ServiceControllerStatus.Running;
        var items = new List<(string, Action?)> { ("打开 Limon Server", ShowFromTray), ("-", null), (StateText, null) };
        if (server.Running) items.Add(("停止服务器", () => Ui.Run(StopServer)));
        else if (svc != ServiceControllerStatus.Running) items.Add(("启动服务器", StartServer));
        if (running && Address.Length > 0)
        {
            items.Add(("复制客户端地址", () => Ui.CopyText(Address)));
            items.Add(("打开管理网页", OpenAdmin));
        }
        items.Add(("-", null));
        items.Add(("退出", Quit));
        tray.SetMenu(items);
        tray.Text = "Limon Server：" + StateText;
    }

    private void StartServer()
    {
        if (!System.IO.File.Exists(ServerCli.Exe))
        {
            Dialog.Info("无法启动", "找不到 limon-server.exe，请重新安装 Limon Server。");
            return;
        }
        if (svc == ServiceControllerStatus.Running)
        {
            Dialog.Info("系统服务正在运行", "已经装成系统服务并在运行，不需要再在本应用里启动。");
            return;
        }
        try
        {
            log.Clear();
            server.Start(settings.Port, settings.PublicHost);
        }
        catch (Exception e) { Dialog.Info("启动失败", e.Message); }
        Refresh();
    }

    private async Task StopServer()
    {
        stopping = true;
        busy = true;
        Render();
        await server.Stop();
        busy = false;
        Refresh();
    }

    private void OpenAdmin()
    {
        var url = SetupUrl.Length > 0 ? SetupUrl : Address.Length > 0 ? ServerText.AdminUrl(Address) : "";
        if (url.Length > 0) Ui.OpenUrl(url);
    }

    private void Render()
    {
        var shape = string.Join("|", server.Running, runInfo?.ToString(), svc, busy, version, settings.Port, settings.PublicHost, settings.AutoRun, svcStatus?.Address, svcStatus?.SetupUrl);
        if (shape == lastShape) return;
        lastShape = shape;
        col.Children.Clear();
        var logo = new Image { Source = AppIcon.Image, Width = 40, Height = 40 };
        col.Children.Add(K.Bar(logo, K.Col(2, K.Title("Limon Server", 18), K.Muted(version.Length > 0 ? "版本 " + version : "", 12)), busy ? K.Spinner(18) : null, 12));

        var running = server.Running || svc == ServiceControllerStatus.Running;
        var dot = K.Dot(running ? (server.Running && runInfo == null ? Th.Warning : Th.Success) : Th.Text3, 9);
        UIElement action = server.Running
            ? K.Btn("停止", () => Ui.Run(StopServer), "secondary", "Fillstop")
            : svc == ServiceControllerStatus.Running ? K.Muted("由系统服务运行", 12.5) : K.Btn("启动", StartServer, "primary", "Fillplay");
        if (action is Button ab) ab.IsEnabled = !busy;
        var stateRow = K.Bar(dot, K.Text(StateText, 15, bold: true), action, 10);
        stateRow.Margin = new Thickness(16, 14, 14, 14);
        var addrRows = new List<UIElement?> { stateRow };
        if (running)
        {
            var addr = Address;
            addrRows.Add(AddrRow("客户端地址", addr.Length > 0 ? addr : server.Running ? "等待服务器启动…" : "正在读取…", addr.Length > 0,
                "在 Limon 客户端登录页填这个地址；# 后面是证书指纹，客户端只认这张证书"));
            if (SetupUrl.Length > 0) addrRows.Add(AddrRow("初始化网址", SetupUrl, true, "还没有管理员：打开这个网址创建管理员并绑定两步验证（只能用一次）"));
            if (addr.Length > 0)
            {
                var open = K.Btn(SetupUrl.Length > 0 ? "打开初始化网页" : "打开管理网页", OpenAdmin, "secondary", "externalLink");
                open.HorizontalAlignment = HorizontalAlignment.Left;
                addrRows.Add(K.Margin(open, 14, 6, 14, 12));
            }
        }
        col.Children.Add(K.Margin(K.Section("运行状态", addrRows.ToArray()), 0, 18, 0, 0));

        // 设置
        var port = K.Input(settings.Port.ToString());
        port.Width = 90;
        port.IsEnabled = !server.Running;
        port.LostFocus += (_, _) =>
        {
            if (int.TryParse(port.Text.Trim(), out var p) && p is > 0 and < 65536) settings.Port = p;
            else port.Text = settings.Port.ToString();
            settings.Save();
        };
        var host = K.Input(settings.PublicHost);
        host.Width = 200;
        host.IsEnabled = !server.Running;
        host.LostFocus += (_, _) =>
        {
            settings.PublicHost = host.Text.Trim();
            settings.Save();
        };
        var pick = K.IconBtn("network", "填入本机地址", null, 16);
        pick.IsEnabled = !server.Running;
        pick.Click += (_, _) =>
        {
            var m = new ContextMenu { PlacementTarget = pick, Placement = PlacementMode.Bottom };
            foreach (var ip in LocalAddresses()) m.Items.Add(K.Item(ip, () =>
            {
                host.Text = ip;
                settings.PublicHost = ip;
                settings.Save();
                lastShape = "";
            }));
            if (m.Items.Count == 0) m.Items.Add(K.Item("没有找到网络地址", null, enabled: false));
            m.IsOpen = true;
        };
        col.Children.Add(K.Margin(K.Section("设置",
            K.SettingRow("端口", port, "客户端与管理网页都走这一个端口（TCP，TLS 1.3）"),
            K.SettingRow("对外地址", K.Row(4, K.WithPlaceholder(host, "域名或 IP"), pick), "其他电脑连这台服务器用的域名或 IP，会写进客户端地址与自签证书；不填只能本机连接"),
            K.SettingRow("打开应用时自动启动服务器", K.Switch(settings.AutoRun, on =>
            {
                settings.AutoRun = on;
                settings.Save();
            })),
            K.SettingRow("登录 Windows 时打开（在托盘运行）", K.Switch(ServerCli.LoginStartEnabled, on => ServerCli.LoginStartEnabled = on)),
            server.Running ? K.SettingRow("数据目录", K.Link("打开", () => Ui.OpenUrl(ServerCli.DataDir))) : null), 0, 18, 0, 0));

        // 系统服务
        FrameworkElement svcButtons = svc == null
            ? K.Btn("安装为系统服务", () => Ui.Run(InstallService), "secondary", "serverCog")
            : K.Row(6,
                svc == ServiceControllerStatus.Running ? K.Btn("停止", () => Ui.Run(() => ServiceCtl("stop-service")), "secondary") : K.Btn("启动", () => Ui.Run(() => ServiceCtl("start-service")), "secondary"),
                K.Btn("重新安装", () => Ui.Run(InstallService), "secondary"),
                K.Btn("卸载", () => Ui.Run(UninstallService), "danger"));
        if (svcButtons is Button sb) sb.IsEnabled = !busy;
        svcButtons.HorizontalAlignment = HorizontalAlignment.Left;
        col.Children.Add(K.Margin(K.Section("系统服务",
            K.SettingRow("状态", K.Text(ServerCli.ServiceStatusText(svc), 13.5, Th.Text2), "装成系统服务后开机自启、出错自动重启，不用登录也在运行；数据在 %ProgramData%\\Limon\\server。安装、启停都需要管理员权限"),
            K.Margin(svcButtons, 14, 4, 14, 12)), 0, 18, 0, 0));

        // 日志
        if (server.Running || log.Text.Length > 0)
        {
            col.Children.Add(K.Margin(K.Text("日志", 13, Th.Text2, bold: true), 4, 22, 0, 8));
            if (log.Parent is Panel pp) pp.Children.Remove(log);
            if (log.Parent is Decorator dd) dd.Child = null;
            col.Children.Add(new Border { BorderBrush = Th.Sep, BorderThickness = new Thickness(1), CornerRadius = new CornerRadius(10), Child = log, Padding = new Thickness(2) });
            log.Background = Th.Bg2;
            log.Foreground = Th.Text;
        }
    }

    private FrameworkElement AddrRow(string label, string value, bool copyable, string info)
    {
        var text = K.Selectable(value, 13, mono: copyable);
        var copy = copyable ? K.IconBtn("copy", "复制", () => tray.Notify("Limon Server", Ui.CopyText(value) ? "已复制" + label : "复制失败"), 15) : null;
        var row = K.Col(4, K.Row(6, K.Text(label, 13, Th.Text2), K.Info(info)), K.Bar(null, text, copy, 6));
        row.Margin = new Thickness(16, 8, 14, 8);
        return row;
    }

    private static IEnumerable<string> LocalAddresses()
    {
        var list = new List<string>();
        try
        {
            foreach (var ni in NetworkInterface.GetAllNetworkInterfaces())
            {
                if (ni.OperationalStatus != OperationalStatus.Up || ni.NetworkInterfaceType == NetworkInterfaceType.Loopback) continue;
                foreach (var ua in ni.GetIPProperties().UnicastAddresses)
                    if (ua.Address.AddressFamily == AddressFamily.InterNetwork && !IPAddress.IsLoopback(ua.Address)) list.Add(ua.Address.ToString());
            }
        }
        catch { }
        try { list.Add(Dns.GetHostName()); } catch { }
        return list.Distinct();
    }

    // ---------- 系统服务（UAC 提权） ----------

    private async Task RunElevated(Func<Task<ProcResult>> run, string ok)
    {
        busy = true;
        lastShape = "";
        Render();
        try
        {
            var r = await run();
            if (r.Code == 1223) return;
            statusAt = DateTime.MinValue;
            if (!r.Ok) Dialog.Info("操作失败", r.Message, this);
            else tray.Notify("Limon Server", ok);
        }
        finally
        {
            busy = false;
            lastShape = "";
            Refresh();
        }
    }

    private async Task InstallService()
    {
        if (!Dialog.Confirm("安装为系统服务", $"用端口 {settings.Port}{(settings.PublicHost.Length > 0 ? "、对外地址 " + settings.PublicHost : "")} 安装系统服务，需要管理员权限。" +
            (server.Running ? "在本应用里运行的服务器会先停止。" : "") + "系统服务用自己的数据目录（%ProgramData%\\Limon\\server），和本应用里运行的数据是分开的。", "安装", owner: this)) return;
        if (server.Running) await StopServer();
        await RunElevated(() => ServerCli.Elevated(ServerText.InstallArgs(settings.Port, settings.PublicHost).ToArray()), "已安装并启动系统服务");
    }

    private async Task UninstallService()
    {
        if (!Dialog.Confirm("卸载系统服务", "卸载后服务器不再开机自启。数据目录保留，以后重新安装可以接着用。", "卸载", danger: true, owner: this)) return;
        await RunElevated(() => ServerCli.Elevated("uninstall-service"), "已卸载系统服务");
    }

    private Task ServiceCtl(string cmd) => RunElevated(() => ServerCli.Elevated(cmd), cmd == "stop-service" ? "已停止系统服务" : "已启动系统服务");
}
