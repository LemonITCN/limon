using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Shell;

namespace Limon;

/// <summary>主窗口里的一页（会话、Worker、定时任务、通知、设置）</summary>
internal abstract class Page
{
    public MainWindow W = null!;
    public AppState S => W.State!;

    /// <summary>顶栏标题区</summary>
    public virtual UIElement? Title => null;

    /// <summary>顶栏右侧按钮</summary>
    public virtual UIElement? Actions => null;

    /// <summary>侧边栏高亮哪一项：session:&lt;id&gt; / new / workers / tasks / notifications / settings</summary>
    public abstract string NavKey { get; }

    public abstract FrameworkElement Build();

    public virtual void Closed() { }

    /// <summary>重建标题与按钮（标题改了时）</summary>
    protected void RefreshHeader() => W.RefreshHeader();
}

/// <summary>
/// 主窗口：未登录时整页是登录页；登录后左侧边栏（宽 280，可收起）+ 右侧主区（docs/ui.md 2）。
/// 宽度 &lt; 1000 时侧边栏默认收起，用顶栏按钮展开为浮层；≥ 1200 时会话页可打开右侧「会话设置」面板。
/// 关闭窗口留在托盘（继续收通知），托盘菜单「退出」才真的退出。
/// </summary>
internal sealed class MainWindow : Window
{
    public static MainWindow? Instance;
    public static bool Quitting;

    public AppState? State;
    private readonly Grid root = new();
    private readonly ContentControl content = new() { Focusable = false };
    private readonly Popup toast = new() { AllowsTransparency = true, Placement = PlacementMode.Center, StaysOpen = true, IsHitTestVisible = false };
    private Tray? tray;
    private bool coldStart = true;

    // 登录后的外壳
    private Grid? shell;
    private Sidebar? sidebar;
    private readonly Border sidebarDock = new();
    private readonly Grid overlay = new() { Visibility = Visibility.Collapsed };
    private readonly Border overlayPanel = new();
    private readonly ContentControl pageHost = new() { Focusable = false };
    private readonly Border headerTitle = new();
    private readonly Border headerActions = new();
    private Button? toggleBtn;
    private readonly Border rightDock = new();
    private UIElement? rightPanel;
    private bool rightOpen;
    public Page? Current;
    private FrameworkElement? lockView;
    public ChatHost? Chat;
    public Updater? Updater;
    /// <summary>内置浏览器面板（docs/browser.md）：主区右侧，可开合、可拖宽度</summary>
    public BrowserPanel? Browser;
    private readonly Border browserDock = new();
    private readonly GridSplitter browserSplitter = new();
    private ColumnDefinition? browserCol;
    private bool browserOpen;

    public MainWindow()
    {
        Instance = this;
        Dialog.DefaultOwner = this;
        Title = "Limon";
        Width = 1240;
        Height = 820;
        MinWidth = 520;
        MinHeight = 480;
        WindowStartupLocation = WindowStartupLocation.CenterScreen;
        Th.Setup(this);
        if (AppIcon.Image is { } img) Icon = img;
        root.Children.Add(content);
        Content = root;
        Th.Changed += () =>
        {
            Th.Setup(this);
            Rebuild();
        };
        SizeChanged += (_, _) => Relayout();
        Closing += (_, e) =>
        {
            if (Quitting) return;
            e.Cancel = true;
            Hide();
        };
        PreviewKeyDown += OnKey;
        tray = new Tray("Limon", AppIcon.TrayIcon(IOPath.Combine(AppInfo.BaseDir, "Resources", "limon.ico")), ShowFromTray);
        tray.SetMenu(new (string, Action?)[] { ("打开 Limon", ShowFromTray), ("新会话", () => { ShowFromTray(); NewSession(); }), ("-", null), ("退出", Quit) });
        Updater = new Updater(this);
    }

    public void ShowFromTray()
    {
        Show();
        if (WindowState == WindowState.Minimized) WindowState = WindowState.Normal;
        Activate();
        Topmost = true;
        Topmost = false;
    }

    public void Quit()
    {
        Quitting = true;
        State?.Disconnect();
        tray?.Dispose();
        tray = null;
        Application.Current.Shutdown();
    }

    // ---------------- 启动与登录 ----------------

    public void Start()
    {
        var saved = SecureStore.Load();
        if (saved is not { } s)
        {
            ShowLogin(null, null);
            return;
        }
        Api api;
        try { api = new Api(s.server); }
        catch (ApiException e)
        {
            ShowLogin(s.server, e.Message);
            return;
        }
        api.SetToken(s.token);
        Ui.Run(() => Boot(api));
    }

    private void ShowLogin(string? server, string? message)
    {
        Teardown();
        content.Content = AuthViews.Login(server, message, (api, token, user, mustChange) =>
        {
            SecureStore.Save(api.Server, token, user.Str("username"));
            coldStart = false;
            if (mustChange) ShowChangePassword(api);
            else Ui.Run(() => Boot(api));
        });
    }

    private void ShowChangePassword(Api api)
    {
        content.Content = AuthViews.ChangePassword(api, () => Ui.Run(() => Boot(api)), () => Ui.Run(() => Logout(api)));
    }

    /// <summary>有令牌后：取 me，按需改密码 / 锁定 / 解锁，再进主界面</summary>
    private async Task Boot(Api api)
    {
        content.Content = Mascot.Empty("正在连接服务器…", K.Spinner(18), 88);
        JObj me;
        try
        {
            // 「每次进入 App」模式：冷启动先锁上（docs/security.md 2.3）
            if (coldStart)
            {
                coldStart = false;
                var pre = await api.Get("/api/me");
                if (pre.ObjOrEmpty("security").Str("twofa_mode") == "launch" && !pre.Bool("locked")) await api.Post("/api/auth/lock");
            }
            me = await api.Get("/api/me");
        }
        catch (ApiException e)
        {
            if (e.Code == "unauthorized")
            {
                SecureStore.Clear();
                api.Dispose();
                ShowLogin(api.Server, "登录已失效，请重新登录");
                return;
            }
            if (e.Code == "password_change_required")
            {
                ShowChangePassword(api);
                return;
            }
            // 网络不通：留在这里给「重试」
            content.Content = K.Empty("wifi", e.Message, K.Row(8, K.Btn("重试", () => Ui.Run(() => Boot(api)), "primary"), K.Btn("退出登录", () => Ui.Run(() => Logout(api)))));
            return;
        }
        if (me.Bool("must_change_password"))
        {
            ShowChangePassword(api);
            return;
        }
        Teardown();
        State = new AppState(api) { Me = me, TokenId = me.Str("token_id") };
        api.AuthProblem += OnAuthProblem;
        State.Locked += () => ShowLock();
        State.Unauthorized += () => OnAuthProblem("unauthorized");
        State.NotificationArrived += OnNotification;
        State.UnreadChanged += UpdateBadge;
        State.BrowserCall += m => Browser?.OnCall(m);
        State.BrowserCancel += id => Browser?.OnCancel(id);
        BuildShell();
        if (me.Bool("locked"))
        {
            ShowLock();
            return;
        }
        await AfterUnlock();
    }

    private async Task AfterUnlock()
    {
        if (State == null) return;
        State.Connect();
        try { await State.LoadAll(); }
        catch (ApiException e) { ShowToast(e.Message); }
        Updater?.Start();
    }

    private void OnAuthProblem(string code)
    {
        if (State == null) return;
        switch (code)
        {
            case "unauthorized":
                var server = State.Api.Server;
                SecureStore.Clear();
                Teardown();
                ShowLogin(server, "登录已失效，请重新登录");
                break;
            case "locked":
                ShowLock();
                break;
            case "password_change_required":
                var api = State.Api;
                Teardown(keepApi: true);
                ShowChangePassword(api);
                break;
        }
    }

    public void ShowLock()
    {
        if (State == null || lockView != null) return;
        State.Disconnect();
        Chat?.SetVisible(false);
        Browser?.SetVisible(false);
        var sec = State.Security;
        var keyId = Settings.Shared.BioKeyId(State.TokenId);
        var useHello = sec.Str("launch_method") == "biometric" && keyId.Length > 0 && State.TokenId.Length > 0;
        lockView = AuthViews.Unlock(State.Api, State.User.Str("username"), State.TokenId, useHello ? keyId : null, () =>
        {
            root.Children.Remove(lockView);
            lockView = null;
            Chat?.SetVisible(overlay.Visibility != Visibility.Visible);
            Browser?.SetVisible(overlay.Visibility != Visibility.Visible);
            Ui.Run(async () =>
            {
                try { await State!.LoadMe(); } catch (ApiException) { }
                await AfterUnlock();
                if (Current is ChatPage cp) cp.Reload();
            });
        }, () => Ui.Run(() => Logout(State!.Api)));
        root.Children.Add(lockView);
    }

    public async Task Logout(Api api)
    {
        try { await api.Post("/api/auth/logout"); }
        catch (ApiException) { }
        SecureStore.Clear();
        var server = api.Server;
        Teardown();
        api.Dispose();
        ShowLogin(server, null);
    }

    private void Teardown(bool keepApi = false)
    {
        Current?.Closed();
        Current = null;
        Chat?.Dispose();
        Chat = null;
        Browser?.Dispose();
        Browser = null;
        browserOpen = false;
        Updater?.Stop();
        if (State != null)
        {
            State.Disconnect();
            if (!keepApi) State.Api.Dispose();
            State = null;
        }
        if (lockView != null) root.Children.Remove(lockView);
        lockView = null;
        shell = null;
        sidebar = null;
        UpdateBadge();
    }

    // ---------------- 外壳与布局 ----------------

    private bool Narrow => ActualWidth > 0 && ActualWidth < 1000;
    public bool Wide => ActualWidth >= 1200;

    private void BuildShell()
    {
        // 这几个常驻容器会被放进新外壳：先从旧外壳里摘下来（不然换外观重建时报「已经是另一个元素的逻辑子元素」）
        foreach (FrameworkElement e in new FrameworkElement[] { sidebarDock, pageHost, headerTitle, headerActions, rightDock, overlay, overlayPanel, browserDock, browserSplitter })
            if (e.Parent is Panel p) p.Children.Remove(e);
        sidebar = new Sidebar(this);
        Chat = new ChatHost(this);
        Browser = new BrowserPanel(this);
        shell = new Grid();
        shell.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        shell.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star), MinWidth = 320 });
        shell.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        browserCol = new ColumnDefinition { Width = new GridLength(0) };
        shell.ColumnDefinitions.Add(browserCol);
        shell.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        sidebarDock.Width = 280;
        sidebarDock.Background = Th.Bg2;
        sidebarDock.BorderBrush = Th.Sep;
        sidebarDock.BorderThickness = new Thickness(0, 0, 1, 0);
        Grid.SetColumn(sidebarDock, 0);
        shell.Children.Add(sidebarDock);

        toggleBtn = K.IconBtn("sidebar", "显示 / 隐藏侧边栏", ToggleSidebar);
        var header = K.Bar(K.Row(4, toggleBtn, headerTitle), null, headerActions);
        header.Margin = new Thickness(10, 8, 12, 8);
        header.MinHeight = 36;
        var headerBox = new Border { Child = header, BorderBrush = Th.Sep, BorderThickness = new Thickness(0, 0, 0, 1) };
        var main = K.Stack(headerBox, pageHost, null);
        Grid.SetColumn(main, 1);
        shell.Children.Add(main);

        rightDock.BorderBrush = Th.Sep;
        rightDock.BorderThickness = new Thickness(1, 0, 0, 0);
        rightDock.Background = Th.Bg;
        rightDock.Visibility = Visibility.Collapsed;
        Grid.SetColumn(rightDock, 4);
        shell.Children.Add(rightDock);

        // 内置浏览器：分隔条（拖宽度）+ 面板
        browserSplitter.Width = 5;
        browserSplitter.Background = Brushes.Transparent;
        browserSplitter.HorizontalAlignment = HorizontalAlignment.Stretch;
        browserSplitter.ResizeDirection = GridResizeDirection.Columns;
        browserSplitter.ResizeBehavior = GridResizeBehavior.PreviousAndNext;
        browserSplitter.Cursor = Cursors.SizeWE;
        browserSplitter.DragCompleted -= OnBrowserResized;
        browserSplitter.DragCompleted += OnBrowserResized;
        Grid.SetColumn(browserSplitter, 2);
        shell.Children.Add(browserSplitter);
        browserDock.BorderBrush = Th.Sep;
        browserDock.BorderThickness = new Thickness(1, 0, 0, 0);
        browserDock.Child = Browser.Element;
        Grid.SetColumn(browserDock, 3);
        shell.Children.Add(browserDock);
        ApplyBrowserLayout();
        if (browserOpen) OpenBrowser();

        // 浮层：半透明遮罩 + 侧边栏 / 会话设置
        overlay.Children.Clear();
        var scrim = new Border { Background = Th.Scrim };
        scrim.MouseLeftButtonDown += (_, _) => CloseOverlay();
        overlay.Children.Add(scrim);
        overlay.Children.Add(overlayPanel);
        Grid.SetColumnSpan(overlay, 5);
        shell.Children.Add(overlay);
        content.Content = shell;
        Navigate(new ChatPage(null));
        Relayout();
    }

    /// <summary>外观变了：整个界面按新配色重建，留在当前页</summary>
    private void Rebuild()
    {
        if (State == null) return;
        var key = Current?.NavKey;
        Current?.Closed();
        Current = null;
        Chat?.Dispose();
        Browser?.Dispose();
        BuildShell();
        if (key == null) return;
        if (key.StartsWith("session:", StringComparison.Ordinal)) OpenSession(key.Substring(8));
        else if (key == "workers") Navigate(new WorkersPage());
        else if (key == "tasks") Navigate(new TasksPage());
        else if (key == "notifications") Navigate(new NotificationsPage());
        else if (key == "settings") Navigate(new SettingsPage());
    }

    private bool sidebarOverlay;

    private void Relayout()
    {
        if (shell == null || sidebar == null) return;
        var collapsed = Narrow || Settings.Shared.SidebarCollapsed;
        if (!sidebarOverlay)
        {
            if (collapsed)
            {
                sidebarDock.Child = null;
                sidebarDock.Visibility = Visibility.Collapsed;
            }
            else
            {
                if (sidebarDock.Child != sidebar)
                {
                    DetachSidebar();
                    sidebarDock.Child = sidebar;
                }
                sidebarDock.Visibility = Visibility.Visible;
            }
        }
        // 会话设置：宽屏停靠在右侧，窄了改成浮层
        if (rightOpen && rightPanel != null)
        {
            if (Wide && overlayPanel.Child != rightPanel)
            {
                rightDock.Child = rightPanel;
                rightDock.Visibility = Visibility.Visible;
            }
            else if (!Wide && rightDock.Child == rightPanel)
            {
                rightDock.Child = null;
                rightDock.Visibility = Visibility.Collapsed;
                rightOpen = false;
            }
        }
    }

    private void DetachSidebar()
    {
        if (overlayPanel.Child == sidebar) overlayPanel.Child = null;
        if (sidebarDock.Child == sidebar) sidebarDock.Child = null;
    }

    public void ToggleSidebar()
    {
        if (sidebar == null) return;
        if (Narrow)
        {
            if (sidebarOverlay) CloseOverlay();
            else OpenOverlay(sidebar, left: true);
            return;
        }
        Settings.Shared.SidebarCollapsed = !Settings.Shared.SidebarCollapsed;
        Relayout();
    }

    private void OpenOverlay(UIElement panel, bool left)
    {
        CloseOverlay();
        DetachSidebar();
        if (panel is FrameworkElement fe)
        {
            if (fe.Parent is Border b) b.Child = null;
        }
        overlayPanel.Child = panel;
        overlayPanel.Width = left ? 280 : 340;
        overlayPanel.HorizontalAlignment = left ? HorizontalAlignment.Left : HorizontalAlignment.Right;
        overlayPanel.Background = left ? Th.Bg2 : Th.Bg;
        overlayPanel.BorderBrush = Th.Sep;
        overlayPanel.BorderThickness = left ? new Thickness(0, 0, 1, 0) : new Thickness(1, 0, 0, 0);
        overlay.Visibility = Visibility.Visible;
        sidebarOverlay = left;
        // WebView2 是独立窗口，盖不住：浮层打开时先藏起来
        Chat?.SetVisible(false);
        Browser?.SetVisible(false);
    }

    public void CloseOverlay()
    {
        if (overlay.Visibility != Visibility.Visible) return;
        overlayPanel.Child = null;
        overlay.Visibility = Visibility.Collapsed;
        sidebarOverlay = false;
        rightOpen = rightDock.Child != null;
        if (lockView == null)
        {
            Chat?.SetVisible(true);
            Browser?.SetVisible(true);
        }
        Relayout();
    }

    /// <summary>会话设置面板：宽屏停靠右侧，否则右侧浮层</summary>
    public void ToggleRightPanel(UIElement panel)
    {
        if (rightOpen && (rightDock.Child == panel || overlayPanel.Child == panel))
        {
            CloseRightPanel();
            return;
        }
        rightPanel = panel;
        rightOpen = true;
        if (Wide)
        {
            if (panel is FrameworkElement { Parent: Border b }) b.Child = null;
            rightDock.Child = panel;
            rightDock.Width = 320;
            rightDock.Visibility = Visibility.Visible;
        }
        else OpenOverlay(panel, left: false);
    }

    public void CloseRightPanel()
    {
        rightOpen = false;
        if (overlayPanel.Child == rightPanel) CloseOverlay();
        rightDock.Child = null;
        rightDock.Visibility = Visibility.Collapsed;
        rightPanel = null;
    }

    // ---------------- 内置浏览器面板 ----------------

    public bool BrowserIsOpen => browserOpen;

    public void OpenBrowser()
    {
        if (Browser == null) return;
        if (!browserOpen)
        {
            browserOpen = true;
            ApplyBrowserLayout();
        }
        Ui.Run(async () =>
        {
            try { await Browser.EnsureInit(); }
            catch (Exception) { }
        });
    }

    public void CloseBrowser()
    {
        browserOpen = false;
        ApplyBrowserLayout();
    }

    public void ToggleBrowser()
    {
        if (browserOpen) CloseBrowser();
        else OpenBrowser();
    }

    private void ApplyBrowserLayout()
    {
        if (browserCol == null) return;
        if (browserOpen)
        {
            browserCol.MinWidth = 340;
            browserCol.Width = new GridLength(Math.Max(340, Settings.Shared.BrowserWidth));
            browserDock.Visibility = Visibility.Visible;
            browserSplitter.Visibility = Visibility.Visible;
        }
        else
        {
            browserCol.MinWidth = 0;
            browserCol.Width = new GridLength(0);
            browserDock.Visibility = Visibility.Collapsed;
            browserSplitter.Visibility = Visibility.Collapsed;
        }
    }

    private void OnBrowserResized(object? sender, DragCompletedEventArgs e)
    {
        if (browserOpen && browserCol != null && browserCol.ActualWidth > 0) Settings.Shared.BrowserWidth = Math.Round(browserCol.ActualWidth);
    }

    public void RefreshHeader()
    {
        headerTitle.Child = Current?.Title;
        headerActions.Child = Current?.Actions;
    }

    public void Navigate(Page p)
    {
        if (sidebarOverlay) CloseOverlay();
        CloseRightPanel();
        Current?.Closed();
        p.W = this;
        Current = p;
        pageHost.Content = p.Build();
        RefreshHeader();
        sidebar?.Highlight(p.NavKey);
        if (State != null) State.OpenSessionId = p is ChatPage cp ? cp.SessionId : null;
    }

    public void OpenSession(string id) => Navigate(new ChatPage(id));

    public void NewSession() => Navigate(new ChatPage(null));

    private void OnKey(object sender, KeyEventArgs e)
    {
        if (State == null || lockView != null) return;
        if (Keyboard.Modifiers == ModifierKeys.Control && e.Key == Key.N)
        {
            NewSession();
            e.Handled = true;
        }
        else if (Keyboard.Modifiers == ModifierKeys.Control && e.Key == Key.OemComma)
        {
            Navigate(new SettingsPage());
            e.Handled = true;
        }
        else if (e.Key == Key.Escape && overlay.Visibility == Visibility.Visible)
        {
            CloseOverlay();
            e.Handled = true;
        }
    }

    // ---------------- 通知与角标 ----------------

    private void OnNotification(JObj n)
    {
        if (State == null || !Settings.Shared.SystemNotifications) return;
        var sid = n.Str("session_id");
        // 前台且正看着这个会话时不弹
        if (IsActive && IsVisible && WindowState != WindowState.Minimized && sid.Length > 0 && State.OpenSessionId == sid) return;
        tray?.Notify(n.Str("title"), n.Str("body"), () =>
        {
            ShowFromTray();
            Ui.Run(async () =>
            {
                try
                {
                    await State!.Api.Post("/api/notifications/read", Json.O("ids", Json.A(n.Str("id"))));
                    await State.LoadUnread();
                }
                catch (ApiException) { }
            });
            if (sid.Length > 0) OpenSession(sid);
            else Navigate(new NotificationsPage());
        }, n.Str("kind") is "task_failed" or "session_error");
    }

    /// <summary>任务栏图标右下角的未读数（TaskbarItemInfo.Overlay）</summary>
    private void UpdateBadge()
    {
        var n = State?.Unread ?? 0;
        sidebar?.SetUnread(n);
        TaskbarItemInfo ??= new TaskbarItemInfo();
        TaskbarItemInfo.Overlay = n > 0 ? BadgeImage(n) : null;
        TaskbarItemInfo.Description = n > 0 ? $"Limon（{n} 条未读通知）" : "Limon";
    }

    private static ImageSource BadgeImage(int n)
    {
        const int size = 32;
        var dv = new DrawingVisual();
        using (var dc = dv.RenderOpen())
        {
            dc.DrawEllipse(Th.Danger, null, new Point(size / 2.0, size / 2.0), size / 2.0, size / 2.0);
            var ft = new FormattedText(n > 99 ? "99+" : n.ToString(), System.Globalization.CultureInfo.InvariantCulture, FlowDirection.LeftToRight,
                new Typeface(new FontFamily("Segoe UI"), FontStyles.Normal, FontWeights.Bold, FontStretches.Normal), n > 9 ? 15 : 20, Brushes.White, 1.0);
            dc.DrawText(ft, new Point((size - ft.Width) / 2, (size - ft.Height) / 2));
        }
        var bmp = new RenderTargetBitmap(size, size, 96, 96, PixelFormats.Pbgra32);
        bmp.Render(dv);
        bmp.Freeze();
        return bmp;
    }

    /// <summary>窗口中间的短提示（「已复制」等），2 秒后消失。用 Popup：能盖在 WebView2 上面</summary>
    public void ShowToast(string text)
    {
        toast.Child = new Border
        {
            Background = Th.B(0xE6202326u), CornerRadius = new CornerRadius(10), Padding = new Thickness(16, 9, 16, 9),
            Child = new TextBlock { Text = text, Foreground = Brushes.White, FontSize = 13, FontFamily = Th.UiFont, TextWrapping = TextWrapping.Wrap, MaxWidth = 420 },
        };
        toast.PlacementTarget = this;
        toast.IsOpen = false;
        toast.IsOpen = true;
        var stamp = DateTime.Now;
        toastStamp = stamp;
        Ui.After(2000, () =>
        {
            if (toastStamp == stamp) toast.IsOpen = false;
        });
    }

    private DateTime toastStamp;

    protected override void OnLocationChanged(EventArgs e)
    {
        base.OnLocationChanged(e);
        toast.IsOpen = false;
    }
}
