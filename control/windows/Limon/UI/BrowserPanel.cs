using System.IO;
using System.Reflection;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;
using Microsoft.Web.WebView2.Core;
using Microsoft.Web.WebView2.Wpf;

namespace Limon;

/// <summary>
/// 内置浏览器（docs/browser.md）：主窗口右侧可开合、可拖宽度的面板，整个 App 一个实例（多个会话共用，最多 8 个标签页）。
/// 独立的 WebView2 环境，用户数据目录 %LOCALAPPDATA%\Limon\BrowserProfile：Cookie、缓存、登录态与对话区的 WebView2（%LOCALAPPDATA%\Limon\WebView2）、
/// 系统里的 Edge 都分开，长期保留。每个页面 document-start 注入 control/shared/browser/agent.js（嵌入资源，含子 frame）。
/// 服务器经事件流发来 browser_call，这里串行排队执行，结果 POST /api/browser/calls/{id}/result。
/// </summary>
internal sealed class BrowserPanel : IDisposable
{
    private readonly MainWindow w;
    private readonly Grid root = new();
    private readonly Grid host = new();
    private readonly List<Tab> tabs = new();
    private int current = -1;
    private bool disposed, visible = true, initStarted;
    private Task? initTask;

    // 工具栏
    private Button backBtn = null!, fwdBtn = null!, tabsBtn = null!;
    private TextBox address = null!;
    private readonly Border aiBar = new() { Visibility = Visibility.Collapsed };
    private readonly Border authBar = new() { Visibility = Visibility.Collapsed };
    private readonly Border dialogBar = new() { Visibility = Visibility.Collapsed };
    private readonly Border errorBox = new() { Visibility = Visibility.Collapsed };

    // 执行
    private readonly Queue<Call> queue = new();
    private Call? active;
    private bool pumping;
    private bool takenOver;
    private string aiText = "";
    /// <summary>「本会话」允许的网站（按 session_id，只在内存里）</summary>
    private static readonly Dictionary<string, HashSet<string>> sessionSites = new();
    /// <summary>用户自己在地址栏打开的网站（这次运行期间对所有会话算已授权）</summary>
    private static readonly HashSet<string> userSites = new();
    /// <summary>最近一张截图的像素换算（click / hover 的 x、y 用）</summary>
    private BrowserText.ShotMap? lastShot;
    private TaskCompletionSource<string>? authWait;

    private static Task<CoreWebView2Environment>? envTask;
    private static string? agentScript;

    private sealed class Call
    {
        public string Id = "", SessionId = "", Tool = "";
        public JObj Args = new();
        public int TimeoutMs;
        public readonly CancellationTokenSource Cts = new();
        public readonly HashSet<string> Once = new();
        public bool Cancelled;
        public string? DownloadNote;
    }

    private sealed class Tab
    {
        public WebView2 View = null!;
        public CoreWebView2 Core = null!;
        public bool Navigating;
        public string? BlockedUri;
        public string? BlockedNote;
        public string? NavError;
        public PendingDialog? Dialog;
        public TaskCompletionSource<bool> DialogSignal = new();
        public readonly Dictionary<string, TaskCompletionSource<string>> Execs = new();
        public string Title => Core?.DocumentTitle ?? "";
        public string Url => Core?.Source ?? "";
    }

    private sealed class PendingDialog
    {
        public Tab Tab = null!;
        public CoreWebView2ScriptDialogOpeningEventArgs Args = null!;
        public CoreWebView2Deferral Deferral = null!;
        public DispatcherTimer? Timer;
        public bool Done;
        public string KindName => Args.Kind switch
        {
            CoreWebView2ScriptDialogKind.Alert => "alert",
            CoreWebView2ScriptDialogKind.Confirm => "confirm",
            CoreWebView2ScriptDialogKind.Prompt => "prompt",
            _ => "离开页面确认",
        };
    }

    public BrowserPanel(MainWindow w)
    {
        this.w = w;
        BuildChrome();
    }

    public FrameworkElement Element => root;

    // ---------------- 注入脚本与环境 ----------------

    /// <summary>control/shared/browser/agent.js（编进 exe 的嵌入资源）</summary>
    public static string AgentScript
    {
        get
        {
            if (agentScript != null) return agentScript;
            using var s = Assembly.GetExecutingAssembly().GetManifestResourceStream("Limon.Browser.agent.js")
                ?? throw new InvalidOperationException("缺少内置浏览器注入脚本 agent.js");
            using var r = new StreamReader(s, System.Text.Encoding.UTF8);
            return agentScript = r.ReadToEnd();
        }
    }

    private static Task<CoreWebView2Environment> Env()
    {
        if (envTask is { IsFaulted: false, IsCanceled: false }) return envTask;
        Directory.CreateDirectory(AppInfo.BrowserProfileDir);
        return envTask = CoreWebView2Environment.CreateAsync(null, AppInfo.BrowserProfileDir, new CoreWebView2EnvironmentOptions { Language = "zh-CN" });
    }

    /// <summary>第一次打开面板或第一次收到调用时建第一个标签页</summary>
    public Task EnsureInit()
    {
        if (initStarted && initTask != null) return initTask;
        initStarted = true;
        return initTask = Init();
    }

    private async Task Init()
    {
        try
        {
            if (tabs.Count == 0) await NewTab("about:blank", null);
            errorBox.Visibility = Visibility.Collapsed;
        }
        catch (Exception e)
        {
            Log.Error("内置浏览器初始化失败：" + e);
            initStarted = false;
            errorBox.Child = K.Empty("alertCircle", "内置浏览器无法启动（需要 Microsoft Edge WebView2 运行库）。",
                K.Btn("下载 WebView2 运行库", () => Ui.OpenUrl("https://go.microsoft.com/fwlink/p/?LinkId=2124703"), "primary"));
            errorBox.Visibility = Visibility.Visible;
            throw;
        }
    }

    // ---------------- 界面 ----------------

    private void BuildChrome()
    {
        root.Background = Th.Bg;
        for (var i = 0; i < 4; i++) root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        root.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });

        backBtn = K.IconBtn("arrowLeft", "后退", () => Current?.Core.GoBack(), 16);
        fwdBtn = K.IconBtn("arrowRight", "前进", () => Current?.Core.GoForward(), 16);
        var reload = K.IconBtn("refresh", "刷新", () => Current?.Core.Reload(), 16);
        address = K.Input();
        address.FontSize = 13;
        address.KeyDown += (_, e) =>
        {
            if (e.Key != Key.Enter) return;
            e.Handled = true;
            UserNavigate(address.Text);
        };
        address.GotKeyboardFocus += (_, _) => address.Dispatcher.BeginInvoke(new Action(address.SelectAll));
        tabsBtn = K.IconBtn("appWindow", "标签页", null, 16);
        tabsBtn.Click += (_, _) => ShowTabsMenu();
        var newTab = K.IconBtn("plus", "新建标签页", () => Ui.Run(async () =>
        {
            if (tabs.Count >= BrowserText.MaxTabs) { w.ShowToast("最多 8 个标签页"); return; }
            await NewTab("about:blank", null);
            address.Focus();
        }), 16);
        var close = K.IconBtn("close", "关闭浏览器", () => w.CloseBrowser(), 16);
        var toolbar = K.Bar(K.Row(0, backBtn, fwdBtn, reload), K.WithPlaceholder(address, "输入网址"), K.Row(0, tabsBtn, newTab, close), 6);
        var bar = new Border { Child = toolbar, Padding = new Thickness(8, 6, 8, 6), BorderBrush = Th.Sep, BorderThickness = new Thickness(0, 0, 0, 1) };
        root.Children.Add(bar);

        foreach (var (b, row) in new[] { (aiBar, 1), (authBar, 2), (dialogBar, 3) })
        {
            b.Padding = new Thickness(12, 8, 10, 8);
            b.BorderBrush = Th.Sep;
            b.BorderThickness = new Thickness(0, 0, 0, 1);
            Grid.SetRow(b, row);
            root.Children.Add(b);
        }
        Grid.SetRow(host, 4);
        root.Children.Add(host);
        Grid.SetRow(errorBox, 4);
        root.Children.Add(errorBox);
        UpdateNav();
    }

    private Tab? Current => current >= 0 && current < tabs.Count ? tabs[current] : null;

    private void UpdateNav()
    {
        var t = Current;
        backBtn.IsEnabled = t?.Core?.CanGoBack ?? false;
        fwdBtn.IsEnabled = t?.Core?.CanGoForward ?? false;
        if (!address.IsKeyboardFocused) address.Text = t == null || t.Url == "about:blank" ? "" : t.Url;
        K.Tip(tabsBtn, $"标签页（{tabs.Count}）");
    }

    private void ShowTabsMenu()
    {
        var m = new ContextMenu { PlacementTarget = tabsBtn, Placement = System.Windows.Controls.Primitives.PlacementMode.Bottom };
        for (var i = 0; i < tabs.Count; i++)
        {
            var idx = i;
            var t = tabs[i];
            var name = t.Title.Length > 0 ? t.Title : t.Url == "about:blank" || t.Url.Length == 0 ? "新标签页" : t.Url;
            if (name.Length > 48) name = name.Substring(0, 48) + "…";
            m.Items.Add(K.Item($"{i + 1}. {name}", () => Select(idx), idx == current));
        }
        m.Items.Add(new Separator());
        m.Items.Add(K.Item("关闭当前标签页", () => CloseTab(current), enabled: tabs.Count > 0));
        m.IsOpen = true;
    }

    private void Select(int i)
    {
        if (i < 0 || i >= tabs.Count) return;
        current = i;
        for (var k = 0; k < tabs.Count; k++) tabs[k].View.Visibility = k == i && visible ? Visibility.Visible : Visibility.Hidden;
        UpdateNav();
        ShowDialogBar();
    }

    private void CloseTab(int i)
    {
        if (i < 0 || i >= tabs.Count) return;
        var t = tabs[i];
        t.Dialog?.Let(d => Resolve(d, false, null));
        foreach (var e in t.Execs.Values) e.TrySetResult(Json.Stringify(Json.O("ok", false, "text", "标签页已关闭")));
        tabs.RemoveAt(i);
        host.Children.Remove(t.View);
        try { t.View.Dispose(); } catch { }
        if (tabs.Count == 0)
        {
            current = -1;
            Ui.Run(async () => { try { await NewTab("about:blank", null); } catch (Exception e) { Log.Error("新建标签页失败：" + e.Message); } });
            return;
        }
        Select(Math.Min(i, tabs.Count - 1));
    }

    /// <summary>浮层、锁屏盖住窗口时藏起来（WebView2 是独立的子窗口，WPF 元素盖不住）</summary>
    public void SetVisible(bool v)
    {
        visible = v;
        Select(current);
    }

    // ---------------- 标签页 ----------------

    private async Task<Tab> NewTab(string? url, CoreWebView2NewWindowRequestedEventArgs? newWindow)
    {
        var env = await Env();
        if (disposed) throw new ObjectDisposedException("BrowserPanel");
        var t = new Tab { View = new WebView2 { DefaultBackgroundColor = System.Drawing.Color.White, Visibility = Visibility.Hidden } };
        host.Children.Add(t.View);
        tabs.Add(t);
        Select(tabs.Count - 1);
        await t.View.EnsureCoreWebView2Async(env);
        t.Core = t.View.CoreWebView2;
        var s = t.Core.Settings;
        s.AreDefaultScriptDialogsEnabled = false;
        s.AreHostObjectsAllowed = false;
        s.IsWebMessageEnabled = true;
        s.IsStatusBarEnabled = true;
        await t.Core.AddScriptToExecuteOnDocumentCreatedAsync(AgentScript);
        Hook(t);
        if (newWindow != null)
        {
            newWindow.NewWindow = t.Core;
            newWindow.Handled = true;
        }
        else t.Core.Navigate(url ?? "about:blank");
        UpdateNav();
        return t;
    }

    private void Hook(Tab t)
    {
        var core = t.Core;
        core.NavigationStarting += (_, e) =>
        {
            t.NavError = null;
            if (!BrowserText.Allowed(e.Uri))
            {
                e.Cancel = true;
                t.Navigating = false;
                t.BlockedNote = "页面想打开 " + Short(e.Uri) + "，内置浏览器只允许 http / https 网址，已拦截";
                Log.Info("内置浏览器拦截了非 http(s) 地址：" + Short(e.Uri));
                return;
            }
            var site = BrowserText.Site(e.Uri);
            // AI 操作期间、不是用户亲手点的导航：没授权的网站先拦下，由执行流程弹授权条后再打开
            if (active != null && !e.IsUserInitiated && site.Length > 0 && !Authorized(site, active))
            {
                e.Cancel = true;
                t.BlockedUri = e.Uri;
                t.Navigating = false;
                return;
            }
            t.Navigating = true;
        };
        core.NavigationCompleted += (_, e) =>
        {
            t.Navigating = false;
            if (!e.IsSuccess && e.WebErrorStatus != CoreWebView2WebErrorStatus.OperationCanceled) t.NavError = ErrorText(e.WebErrorStatus);
            if (t == Current) UpdateNav();
        };
        core.SourceChanged += (_, _) => { if (t == Current) UpdateNav(); };
        core.HistoryChanged += (_, _) => { if (t == Current) UpdateNav(); };
        core.DocumentTitleChanged += (_, _) => { if (t == Current) UpdateNav(); };
        core.NewWindowRequested += (_, e) =>
        {
            if (!string.IsNullOrEmpty(e.Uri) && !BrowserText.Allowed(e.Uri))
            {
                e.Handled = true;
                t.BlockedNote = "页面想打开 " + Short(e.Uri) + "，内置浏览器只允许 http / https 网址，已拦截";
                return;
            }
            if (tabs.Count >= BrowserText.MaxTabs)
            {
                // 标签页满了：在当前标签打开
                e.Handled = true;
                if (!string.IsNullOrEmpty(e.Uri)) core.Navigate(e.Uri);
                return;
            }
            var def = e.GetDeferral();
            Ui.Run(async () =>
            {
                try { await NewTab(null, e); }
                catch (Exception ex)
                {
                    Log.Error("新窗口改开标签页失败：" + ex.Message);
                    e.Handled = true;
                }
                finally { def.Complete(); }
            });
        };
        core.ScriptDialogOpening += (_, e) =>
        {
            var d = new PendingDialog { Tab = t, Args = e, Deferral = e.GetDeferral() };
            t.Dialog?.Let(old => Resolve(old, false, null));
            t.Dialog = d;
            // 60 秒没人处理自动取消（confirm 返回 false）
            d.Timer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(60) };
            d.Timer.Tick += (_, _) => Resolve(d, false, null);
            d.Timer.Start();
            t.DialogSignal.TrySetResult(true);
            if (t != Current) Select(tabs.IndexOf(t));
            ShowDialogBar();
        };
        core.DownloadStarting += (_, e) =>
        {
            // AI 操作期间触发的下载一律取消（一期只允许用户自己下载）
            if (active == null) return;
            e.Cancel = true;
            active.DownloadNote = "页面开始下载 " + IOPath.GetFileName(e.ResultFilePath) + "，模型触发的下载已取消；需要的话请用户在浏览器面板里自己下载";
        };
        core.WebMessageReceived += (_, e) =>
        {
            object? msg;
            try { msg = Json.Parse(e.WebMessageAsJson); }
            catch { return; }
            if (msg is not JObj m || !m.Bool("limonAgent")) return;
            if (t.Execs.TryGetValue(m.Str("id"), out var tcs)) tcs.TrySetResult(m.Str("result"));
        };
        core.ProcessFailed += (_, e) =>
        {
            Log.Error("内置浏览器进程异常：" + e.ProcessFailedKind);
            foreach (var x in t.Execs.Values) x.TrySetResult(Json.Stringify(Json.O("ok", false, "text", "网页进程崩溃了，已重新加载")));
            if (e.ProcessFailedKind is CoreWebView2ProcessFailedKind.RenderProcessExited or CoreWebView2ProcessFailedKind.RenderProcessUnresponsive) core.Reload();
        };
    }

    private static string Short(string url) => url.Length > 80 ? url.Substring(0, 80) + "…" : url;

    private static string ErrorText(CoreWebView2WebErrorStatus s) => s switch
    {
        CoreWebView2WebErrorStatus.HostNameNotResolved => "找不到这个网站（域名解析失败）",
        CoreWebView2WebErrorStatus.ConnectionAborted or CoreWebView2WebErrorStatus.ConnectionReset or CoreWebView2WebErrorStatus.Disconnected => "连接中断",
        CoreWebView2WebErrorStatus.CannotConnect => "连不上这个网站",
        CoreWebView2WebErrorStatus.Timeout => "打开超时",
        CoreWebView2WebErrorStatus.CertificateCommonNameIsIncorrect or CoreWebView2WebErrorStatus.CertificateExpired or CoreWebView2WebErrorStatus.ClientCertificateContainsErrors or CoreWebView2WebErrorStatus.CertificateRevoked or CoreWebView2WebErrorStatus.CertificateIsInvalid => "网站证书有问题",
        _ => "打开失败（" + s + "）",
    };

    /// <summary>用户在地址栏输入：视为本会话已授权</summary>
    private void UserNavigate(string text)
    {
        var url = BrowserText.FromAddressBar(text);
        if (url == null)
        {
            w.ShowToast("请输入 http:// 或 https:// 网址");
            return;
        }
        var site = BrowserText.Site(url);
        if (site.Length > 0)
        {
            userSites.Add(site);
            if (w.State?.OpenSessionId is { } sid) SitesOf(sid).Add(site);
        }
        Ui.Run(async () =>
        {
            await EnsureInit();
            Current?.Core.Navigate(url);
            Current?.View.Focus();
        });
    }

    // ---------------- 弹窗 ----------------

    private PendingDialog? AnyDialog => Current?.Dialog ?? tabs.Select(t => t.Dialog).FirstOrDefault(d => d != null);

    private void ShowDialogBar()
    {
        var d = AnyDialog;
        if (d == null)
        {
            dialogBar.Visibility = Visibility.Collapsed;
            dialogBar.Child = null;
            return;
        }
        var msg = new TextBlock { Text = d.Args.Message, TextWrapping = TextWrapping.Wrap, Foreground = Th.Text, FontSize = 13, MaxHeight = 120 };
        TextBox? input = null;
        var col = new StackPanel();
        col.Children.Add(K.Margin(K.Muted("网页弹窗" + (d.Tab != Current ? $"（标签页 {tabs.IndexOf(d.Tab) + 1}）" : ""), 12), 0, 0, 0, 4));
        col.Children.Add(msg);
        if (d.Args.Kind == CoreWebView2ScriptDialogKind.Prompt)
        {
            input = K.Input(d.Args.DefaultText);
            col.Children.Add(K.Margin(input, 0, 6, 0, 0));
        }
        var ok = K.Btn("确定", () => Resolve(d, true, input?.Text), "primary");
        var buttons = d.Args.Kind == CoreWebView2ScriptDialogKind.Alert ? K.Row(6, ok) : K.Row(6, K.Btn("取消", () => Resolve(d, false, null)), ok);
        dialogBar.Child = K.Bar(K.Icon("info", 16, Th.Text2), col, buttons, 10);
        dialogBar.Background = Th.Bg2;
        dialogBar.Visibility = Visibility.Visible;
    }

    private void Resolve(PendingDialog d, bool accept, string? text)
    {
        if (d.Done) return;
        d.Done = true;
        d.Timer?.Stop();
        try
        {
            if (accept)
            {
                if (d.Args.Kind == CoreWebView2ScriptDialogKind.Prompt) d.Args.ResultText = text ?? d.Args.DefaultText;
                d.Args.Accept();
            }
            d.Deferral.Complete();
        }
        catch (Exception e) { Log.Error("处理网页弹窗失败：" + e.Message); }
        if (d.Tab.Dialog == d)
        {
            d.Tab.Dialog = null;
            d.Tab.DialogSignal = new TaskCompletionSource<bool>();
        }
        ShowDialogBar();
    }

    private string DialogHint()
    {
        var d = AnyDialog;
        return d == null ? "" : $"\n页面有一个弹窗：{d.KindName}「{Clip(d.Args.Message, 200)}」，用 browser_dialog 处理";
    }

    private static string Clip(string s, int n) => s.Length > n ? s.Substring(0, n) + "…" : s;

    // ---------------- 授权 ----------------

    private static HashSet<string> SitesOf(string sessionId)
    {
        if (!sessionSites.TryGetValue(sessionId, out var set)) sessionSites[sessionId] = set = new HashSet<string>();
        return set;
    }

    private static bool Authorized(string site, Call c) =>
        site.Length == 0 || c.Once.Contains(site) || userSites.Contains(site) || Settings.Shared.BrowserSites.Contains(site) || SitesOf(c.SessionId).Contains(site);

    /// <summary>浏览器顶部授权条，最多等 5 分钟；返回是否允许</summary>
    private async Task<bool> AskSite(Call c, string site)
    {
        if (Authorized(site, c)) return true;
        w.OpenBrowser();
        var tcs = new TaskCompletionSource<string>();
        authWait = tcs;
        var text = new TextBlock { Foreground = Th.Text, FontSize = 13, TextWrapping = TextWrapping.Wrap, VerticalAlignment = VerticalAlignment.Center };
        text.Inlines.Add(new System.Windows.Documents.Run("Limon 想访问 "));
        text.Inlines.Add(new System.Windows.Documents.Run(site) { FontWeight = FontWeights.SemiBold });
        var buttons = new WrapPanel { HorizontalAlignment = HorizontalAlignment.Right };
        foreach (var (label, key, kind) in new[] { ("仅这次", "once", "secondary"), ("本会话", "session", "secondary"), ("一直允许", "always", "primary"), ("拒绝", "deny", "danger") })
            buttons.Children.Add(K.Margin(K.Btn(label, () => tcs.TrySetResult(key), kind), 6, 2, 0, 2));
        var g = K.Bar(K.Icon("shield", 16, Th.Accent), text, buttons, 10);
        authBar.Child = g;
        authBar.Background = Th.WarningSoft;
        authBar.Visibility = Visibility.Visible;
        string r;
        try
        {
            var timeout = Task.Delay(TimeSpan.FromMinutes(5), c.Cts.Token);
            var done = await Task.WhenAny(tcs.Task, timeout);
            r = done == tcs.Task ? tcs.Task.Result : "deny";
        }
        finally
        {
            if (authWait == tcs)
            {
                authWait = null;
                authBar.Visibility = Visibility.Collapsed;
                authBar.Child = null;
            }
        }
        c.Cts.Token.ThrowIfCancellationRequested();
        switch (r)
        {
            case "once": c.Once.Add(site); return true;
            case "session": SitesOf(c.SessionId).Add(site); return true;
            case "always": Settings.Shared.AllowSite(site); return true;
            default: return false;
        }
    }

    // ---------------- 「AI 正在操作」条 ----------------

    private void ShowAiBar()
    {
        if (takenOver)
        {
            aiBar.Child = K.Bar(K.Icon("hand", 16, Th.Accent), K.Text("你正在操作浏览器，AI 已暂停", 13), K.Btn("交还", () =>
            {
                takenOver = false;
                ShowAiBar();
            }, "primary"), 10);
            aiBar.Background = Th.Bg2;
            aiBar.Visibility = Visibility.Visible;
            return;
        }
        if (active == null)
        {
            aiBar.Visibility = Visibility.Collapsed;
            aiBar.Child = null;
            return;
        }
        var sid = active.SessionId;
        var label = new TextBlock { Text = "AI 正在操作：" + aiText, Foreground = Th.Text, FontSize = 13, TextTrimming = TextTrimming.CharacterEllipsis, VerticalAlignment = VerticalAlignment.Center };
        K.Tip(label, aiText);
        aiBar.Child = K.Bar(K.Icon("cursor", 16, Th.Accent), label, K.Row(6,
            K.Btn("停止", () => Stop(sid), "danger"),
            K.Btn("接管", () =>
            {
                takenOver = true;
                active?.Cts.Cancel();
                ShowAiBar();
            })), 10);
        aiBar.Background = Th.Selection;
        aiBar.Visibility = Visibility.Visible;
    }

    private void Stop(string sessionId)
    {
        active?.Cts.Cancel();
        foreach (var c in queue.Where(c => c.SessionId == sessionId)) c.Cancelled = true;
        var api = w.State?.Api;
        if (api == null || sessionId.Length == 0) return;
        Ui.Run(async () =>
        {
            try { await api.Post($"/api/sessions/{Uri.EscapeDataString(sessionId)}/cancel"); }
            catch (ApiException e) { w.ShowToast(e.Message); }
        });
    }

    // ---------------- 执行 browser_call ----------------

    public void OnCall(JObj m)
    {
        var c = new Call
        {
            Id = m.Str("call_id"), SessionId = m.Str("session_id"), Tool = m.Str("tool"),
            Args = m.ObjOrEmpty("args"), TimeoutMs = Math.Max(5000, m.Int("timeout_ms", 30000)),
        };
        if (!BrowserText.ValidId(c.Id)) return;
        if (!Settings.Shared.BrowserEnabled)
        {
            Post(c, Fail("这台设备的内置浏览器已关闭"));
            return;
        }
        queue.Enqueue(c);
        w.OpenBrowser();
        Ui.Run(Pump);
    }

    public void OnCancel(string callId)
    {
        if (active?.Id == callId) active.Cts.Cancel();
        foreach (var c in queue.Where(c => c.Id == callId)) c.Cancelled = true;
    }

    private async Task Pump()
    {
        if (pumping) return;
        pumping = true;
        try
        {
            while (queue.Count > 0 && !disposed)
            {
                var c = queue.Dequeue();
                if (c.Cancelled)
                {
                    Post(c, Fail("已停止"));
                    continue;
                }
                if (takenOver)
                {
                    Post(c, Fail("用户正在接管浏览器，请等用户交还后再操作"));
                    continue;
                }
                active = c;
                aiText = c.Args.Str("summary") is { Length: > 0 } sm ? sm : BrowserText.Title(c.Tool);
                ShowAiBar();
                JObj r;
                c.Cts.CancelAfter(Math.Max(3000, c.TimeoutMs - 2000));
                try
                {
                    await EnsureInit();
                    r = await Run(c);
                }
                catch (OperationCanceledException)
                {
                    r = Fail(takenOver ? "用户接管了浏览器，这一步已停止" : c.Cts.IsCancellationRequested && !c.Cancelled ? "已停止或超时" : "已停止");
                }
                catch (Exception e)
                {
                    Log.Error($"浏览器工具 {c.Tool} 出错：" + e);
                    r = Fail("内置浏览器出错：" + e.Message);
                }
                var t = Current;
                var text = r.Str("text");
                if (c.DownloadNote != null) text += "\n" + c.DownloadNote;
                if (t?.BlockedNote != null)
                {
                    text += "\n" + t.BlockedNote;
                    t.BlockedNote = null;
                }
                if (c.Tool != "dialog") text += DialogHint();
                r["text"] = text;
                if (t != null)
                {
                    r.SetIf("url", t.Url);
                    r.SetIf("title", t.Title);
                }
                active = null;
                Post(c, r);
            }
        }
        finally
        {
            pumping = false;
            active = null;
            // 连续几步之间不要闪：空闲 1.5 秒后再收起
            Ui.After(1500, () => { if (active == null && !disposed) ShowAiBar(); });
        }
    }

    private void Post(Call c, JObj r)
    {
        var api = w.State?.Api;
        if (api == null) return;
        Ui.Run(async () =>
        {
            try { await api.Post($"/api/browser/calls/{c.Id}/result", r); }
            catch (ApiException e) { Log.Error("回传浏览器结果失败：" + e.Message); }
        });
    }

    private static JObj Fail(string text) => Json.O("ok", false, "text", text);

    private async Task<JObj> Run(Call c)
    {
        var a = c.Args;
        var ct = c.Cts.Token;
        switch (c.Tool)
        {
            case "navigate": return await Navigate(c);
            case "tabs": return await Tabs(c);
            case "screenshot": return await Screenshot(c);
            case "wait_for": return await WaitFor(c);
            case "dialog": return await DialogTool(c);
        }
        var cmd = BrowserText.Command(c.Tool);
        if (cmd == null) return Fail("不支持的浏览器工具 " + c.Tool);
        var t = Current ?? throw new InvalidOperationException("没有打开的标签页");
        if (t.Dialog != null) return Fail("页面有一个弹窗还没处理，先用 browser_dialog 处理");
        var args = a.Clone();
        args.Remove("summary");
        args.Remove("confirmed");
        if (c.Tool is "click" or "hover" && !args.Has("ref") && args.Has("x") && args.Has("y"))
        {
            var map = lastShot ?? await DefaultMap(t, ct);
            var (x, y) = map.ToCss(args.Num("x"), args.Num("y"));
            args["x"] = x;
            args["y"] = y;
        }
        if (!BrowserText.AppendsSnapshot(c.Tool))
        {
            var timeout = c.Tool == "evaluate" ? 25000 : 15000;
            var res = await Exec(t, cmd, args, timeout, ct);
            return Json.O("ok", res.Bool("ok"), "text", res.Str("text"));
        }

        // 写操作：执行 → 跟着可能的跳转（含授权）→ 等稳定 → 新快照
        var before = t.Url;
        var r = await Exec(t, cmd, args, 15000, ct);
        if (!r.Bool("ok") && !r.Bool("navigated")) return Json.O("ok", false, "text", r.Str("text"));
        var actionText = r.Bool("navigated") ? "已执行" : r.Str("text");
        await Task.Delay(250, ct);
        var nt = Current ?? t;
        if (nt != t) actionText += $"\n页面在新标签页（{tabs.IndexOf(nt) + 1}）打开";
        var navFail = await FollowNavigation(c, nt);
        if (navFail != null) return Json.O("ok", true, "text", actionText + "\n" + navFail + "\n" + await Snap(nt, ct));
        var prefix = nt.Url != before ? "页面已跳转到 " + nt.Url + "\n" : "";
        return Json.O("ok", true, "text", prefix + actionText + "\n" + await Settled(nt, ct));
    }

    /// <summary>动作之后：等进行中的导航；被拦下的新网站弹授权条，允许就打开，拒绝就停在原页面。返回失败说明或 null</summary>
    private async Task<string?> FollowNavigation(Call c, Tab t)
    {
        for (var round = 0; round < 6; round++)
        {
            await WaitLoad(t, c.Cts.Token, 30000);
            if (t.BlockedUri is not { } blocked) return t.NavError;
            t.BlockedUri = null;
            var site = BrowserText.Site(blocked);
            if (!await AskSite(c, site)) return $"用户没有允许访问 {site}，已停在原页面";
            t.Navigating = true;
            t.Core.Navigate(blocked);
        }
        return "跳转次数太多，已停止";
    }

    private static async Task WaitLoad(Tab t, CancellationToken ct, int ms)
    {
        var end = Environment.TickCount + ms;
        while (t.Navigating && t.BlockedUri == null && Environment.TickCount - end < 0) await Task.Delay(100, ct);
    }

    /// <summary>settle {max:3000} → snapshot {max_chars:8000}</summary>
    private async Task<string> Settled(Tab t, CancellationToken ct)
    {
        if (t.Dialog == null) await Exec(t, "settle", Json.O("max", 3000), 5000, ct);
        return await Snap(t, ct);
    }

    private async Task<string> Snap(Tab t, CancellationToken ct)
    {
        if (t.Dialog != null) return "";
        var s = await Exec(t, "snapshot", Json.O("max_chars", 8000), 10000, ct);
        return s.Str("text");
    }

    private async Task<JObj> Navigate(Call c)
    {
        var a = c.Args;
        var ct = c.Cts.Token;
        var url = a.Str("url").Trim();
        Tab t;
        if (a.Bool("new_tab"))
        {
            if (tabs.Count >= BrowserText.MaxTabs) return Fail("最多 8 个标签页，请先用 browser_tabs 关闭不用的");
            t = await NewTab("about:blank", null);
        }
        else t = Current ?? throw new InvalidOperationException("没有打开的标签页");
        if (t.Dialog != null) Resolve(t.Dialog, false, null);
        switch (url.ToLowerInvariant())
        {
            case "back":
            case "forward":
            case "reload":
                t.NavError = null;
                if (url.Equals("back", StringComparison.OrdinalIgnoreCase))
                {
                    if (!t.Core.CanGoBack) return Fail("没有可以后退的页面");
                    t.Core.GoBack();
                }
                else if (url.Equals("forward", StringComparison.OrdinalIgnoreCase))
                {
                    if (!t.Core.CanGoForward) return Fail("没有可以前进的页面");
                    t.Core.GoForward();
                }
                else t.Core.Reload();
                await Task.Delay(300, ct);
                break;
            default:
                if (!BrowserText.Allowed(url)) return Fail("只能打开 http:// 或 https:// 网址");
                var site = BrowserText.Site(url);
                if (!await AskSite(c, site)) return Fail($"用户没有允许访问 {site}");
                t.NavError = null;
                t.BlockedUri = null;
                t.Navigating = true;
                t.Core.Navigate(url);
                break;
        }
        var err = await FollowNavigation(c, t);
        if (err != null && err.StartsWith("用户没有允许", StringComparison.Ordinal)) return Fail(err);
        var snap = await Settled(t, ct);
        return Json.O("ok", err == null, "text", (err != null ? err + "\n" : "") + snap);
    }

    private async Task<JObj> Tabs(Call c)
    {
        var a = c.Args;
        var n = a.Int("tab");
        switch (a.Str("action", "list"))
        {
            case "new":
                if (tabs.Count >= BrowserText.MaxTabs) return Fail("最多 8 个标签页，请先关闭不用的");
                var url = a.Str("url").Trim();
                if (url.Length > 0 && !BrowserText.Allowed(url)) return Fail("只能打开 http:// 或 https:// 网址");
                if (url.Length > 0)
                {
                    var site = BrowserText.Site(url);
                    if (!await AskSite(c, site)) return Fail($"用户没有允许访问 {site}");
                }
                var t = await NewTab("about:blank", null);
                if (url.Length > 0)
                {
                    t.Navigating = true;
                    t.Core.Navigate(url);
                    var err = await FollowNavigation(c, t);
                    if (err != null) return Json.O("ok", false, "text", err + "\n" + TabListText());
                    await Exec(t, "settle", Json.O("max", 3000), 5000, c.Cts.Token);
                }
                break;
            case "select":
                if (n < 1 || n > tabs.Count) return Fail($"没有标签页 {n}\n" + TabListText());
                Select(n - 1);
                break;
            case "close":
                if (n < 1 || n > tabs.Count) return Fail($"没有标签页 {n}\n" + TabListText());
                CloseTab(n - 1);
                await Task.Delay(200, c.Cts.Token);
                break;
            case "list":
                break;
            default:
                return Fail("action 只能是 list / new / select / close");
        }
        return Json.O("ok", true, "text", TabListText());
    }

    private string TabListText() => BrowserText.TabList(tabs.Select(t => (t.Title, t.Url)).ToList(), current);

    private async Task<JObj> WaitFor(Call c)
    {
        var a = c.Args;
        var ct = c.Cts.Token;
        var t = Current ?? throw new InvalidOperationException("没有打开的标签页");
        var text = a.Str("text");
        var gone = a.Str("text_gone");
        var seconds = Math.Min(30, Math.Max(0, a.Num("seconds")));
        if (text.Length == 0 && gone.Length == 0)
        {
            await Task.Delay(TimeSpan.FromSeconds(seconds > 0 ? seconds : 1), ct);
            return Json.O("ok", true, "text", $"已等待 {Json.FormatNumber(seconds > 0 ? seconds : 1)} 秒");
        }
        var limit = Math.Min(seconds > 0 ? seconds * 1000 : 30000, c.TimeoutMs - 3000);
        var end = Environment.TickCount + (int)limit;
        while (true)
        {
            if (t.Dialog != null) return Fail("页面有一个弹窗还没处理，先用 browser_dialog 处理");
            var r = await Exec(t, "has_text", Json.O("text", text, "text_gone", gone), 5000, ct);
            var ok = (text.Length == 0 || r.Bool("found")) && (gone.Length == 0 || r.Bool("gone"));
            if (ok) return Json.O("ok", true, "text", text.Length > 0 ? $"已出现「{text}」" : $"「{gone}」已消失");
            if (Environment.TickCount - end >= 0)
                return Fail($"等了 {Math.Round(limit / 1000)} 秒，" + (text.Length > 0 ? $"没有出现「{text}」" : $"「{gone}」还在"));
            await Task.Delay(300, ct);
        }
    }

    private async Task<JObj> DialogTool(Call c)
    {
        var d = AnyDialog;
        if (d == null) return Fail("当前没有网页弹窗");
        var accept = c.Args.Bool("accept", true);
        var kind = d.KindName;
        var msg = d.Args.Message;
        Resolve(d, accept, c.Args["prompt_text"] is string s ? s : null);
        await Task.Delay(300, c.Cts.Token);
        var t = Current!;
        await WaitLoad(t, c.Cts.Token, 10000);
        var snap = await Settled(t, c.Cts.Token);
        return Json.O("ok", true, "text", $"已{(accept ? "确定" : "取消")} {kind}「{Clip(msg, 200)}」\n" + snap);
    }

    // ---------------- 截图 ----------------

    private async Task<BrowserText.ShotMap> DefaultMap(Tab t, CancellationToken ct)
    {
        var st = await Exec(t, "state", new JObj(), 5000, ct);
        var vp = st.ObjOrEmpty("viewport");
        var vw = vp.Num("width", t.View.ActualWidth);
        var vh = vp.Num("height", t.View.ActualHeight);
        return BrowserText.DefaultMap(vw, vh, vp.Num("dpr", 1));
    }

    private async Task<JObj> Screenshot(Call c)
    {
        var ct = c.Cts.Token;
        var t = Current ?? throw new InvalidOperationException("没有打开的标签页");
        var refId = c.Args.Str("ref");
        JObj? rect = null;
        double vw = t.View.ActualWidth, vh = t.View.ActualHeight;
        if (t.Dialog == null)
        {
            if (refId.Length > 0)
            {
                var r = await Exec(t, "rect", Json.O("ref", refId), 8000, ct);
                if (!r.Bool("ok")) return Json.O("ok", false, "text", r.Str("text"));
                rect = r.ObjOrEmpty("rect");
                vw = r.ObjOrEmpty("viewport").Num("width", vw);
                vh = r.ObjOrEmpty("viewport").Num("height", vh);
                await Task.Delay(150, ct);
            }
            else
            {
                var st = await Exec(t, "state", new JObj(), 5000, ct);
                vw = st.ObjOrEmpty("viewport").Num("width", vw);
                vh = st.ObjOrEmpty("viewport").Num("height", vh);
            }
        }
        else if (refId.Length > 0) return Fail("页面有一个弹窗还没处理，先用 browser_dialog 处理");

        BitmapSource src;
        using (var ms = new MemoryStream())
        {
            var cap = t.Core.CapturePreviewAsync(CoreWebView2CapturePreviewImageFormat.Jpeg, ms);
            if (await Task.WhenAny(cap, Task.Delay(10000, ct)) != cap) return Fail("截图超时（浏览器面板不可见时截不到）");
            await cap;
            if (ms.Length == 0) return Fail("截图失败（浏览器面板不可见时截不到）");
            ms.Position = 0;
            src = BitmapFrame.Create(ms, BitmapCreateOptions.IgnoreColorProfile, BitmapCacheOption.OnLoad);
        }
        var perCss = vw > 0 ? src.PixelWidth / vw : 1;
        double cssLeft = 0, cssTop = 0, cssW = vw;
        BitmapSource img = src;
        if (rect != null)
        {
            var l = Math.Max(0, rect.Num("left"));
            var tp = Math.Max(0, rect.Num("top"));
            var r = Math.Min(vw, rect.Num("left") + rect.Num("width"));
            var b = Math.Min(vh, rect.Num("top") + rect.Num("height"));
            var px = new Int32Rect((int)Math.Floor(l * perCss), (int)Math.Floor(tp * perCss), 0, 0);
            px.Width = Math.Min(src.PixelWidth - px.X, (int)Math.Ceiling((r - l) * perCss));
            px.Height = Math.Min(src.PixelHeight - px.Y, (int)Math.Ceiling((b - tp) * perCss));
            if (px.Width <= 0 || px.Height <= 0) return Fail("元素不在可见区域，截不到");
            img = new CroppedBitmap(src, px);
            cssLeft = l;
            cssTop = tp;
            cssW = px.Width / perCss;
        }
        var (ow, oh) = BrowserText.ShotSize(img.PixelWidth, img.PixelHeight);
        if (ow != img.PixelWidth) img = new TransformedBitmap(img, new ScaleTransform((double)ow / img.PixelWidth, (double)oh / img.PixelHeight));
        var enc = new JpegBitmapEncoder { QualityLevel = 82 };
        enc.Frames.Add(BitmapFrame.Create(img));
        string b64;
        using (var outMs = new MemoryStream())
        {
            enc.Save(outMs);
            b64 = Convert.ToBase64String(outMs.ToArray());
        }
        lastShot = new BrowserText.ShotMap(cssW / img.PixelWidth, cssLeft, cssTop);
        var note = c.Args.Bool("full_page") ? "（暂不支持整页截图，这是可见区域）" : "";
        return Json.O("ok", true, "text", $"截图 {img.PixelWidth}×{img.PixelHeight} 像素{note}，坐标按这张图的像素" + (rect != null ? $"（元素 {refId} 的区域）" : ""),
            "image", b64, "image_mime", "image/jpeg");
    }

    // ---------------- 调用注入脚本 ----------------

    /// <summary>
    /// 在页面里执行 __limonAgent.run(json, id)，结果经 chrome.webview.postMessage 回来（WebView2 的 ExecuteScriptAsync 拿不到 Promise 结果）。
    /// 页面弹出 alert / confirm 时页面脚本会停住：这时不再等，返回 navigated=false 并提示处理弹窗。
    /// </summary>
    private async Task<JObj> Exec(Tab t, string cmd, JObj args, int timeoutMs, CancellationToken ct)
    {
        ct.ThrowIfCancellationRequested();
        if (t.Dialog != null) return Fail("页面有一个弹窗还没处理，先用 browser_dialog 处理");
        var id = Guid.NewGuid().ToString("N");
        var tcs = new TaskCompletionSource<string>();
        t.Execs[id] = tcs;
        var json = Json.Stringify(Json.O("cmd", cmd, "args", args));
        var call = "(function(){try{return !!(window.__limonAgent&&window.__limonAgent.run(" + Json.Stringify(json) + "," + Json.Stringify(id) + "));}catch(e){return false;}})()";
        var startUrl = t.Url;
        var dialog = t.DialogSignal.Task;
        try
        {
            var started = await Race(t.Core.ExecuteScriptAsync(call), dialog, 8000, ct);
            if (started == null) return dialog.IsCompleted ? Fail("页面弹出了弹窗，先用 browser_dialog 处理") : Fail("页面没有响应");
            if (started != "true")
            {
                // 页面在注入前就加载了（或者脚本被页面换掉）：补注入一次再试
                await Race(t.Core.ExecuteScriptAsync(AgentScript), dialog, 8000, ct);
                started = await Race(t.Core.ExecuteScriptAsync(call), dialog, 8000, ct);
                if (started != "true") return Fail("这个页面里执行不了操作脚本（页面还在加载，或者不是普通网页）");
            }
            var done = await Task.WhenAny(tcs.Task, dialog, Task.Delay(timeoutMs, ct));
            ct.ThrowIfCancellationRequested();
            if (done == tcs.Task)
            {
                var o = Json.TryParse(tcs.Task.Result, out var v) ? v as JObj : null;
                return o ?? Fail("操作脚本返回的结果看不懂");
            }
            if (done == dialog) return Json.O("ok", false, "navigated", true, "text", "已执行，页面弹出了弹窗");
            // 结果没回来但页面已经换了（点击后跳转，旧页面来不及送回结果）
            if (t.Url != startUrl || t.Navigating) return Json.O("ok", false, "navigated", true, "text", "已执行");
            return Fail("页面没有响应（等了 " + timeoutMs / 1000 + " 秒）");
        }
        finally { t.Execs.Remove(id); }
    }

    /// <summary>等脚本返回；弹窗出现或超时返回 null</summary>
    private static async Task<string?> Race(Task<string> script, Task dialog, int ms, CancellationToken ct)
    {
        var done = await Task.WhenAny(script, dialog, Task.Delay(ms, ct));
        ct.ThrowIfCancellationRequested();
        return done == script ? script.Result : null;
    }

    // ---------------- 清除数据 ----------------

    /// <summary>清除内置浏览器的 Cookie、缓存、登录态等全部数据，并把标签页恢复成一个空白页</summary>
    public async Task ClearData()
    {
        if (tabs.FirstOrDefault(x => x.Core != null) is { } t)
        {
            await t.Core.Profile.ClearBrowsingDataAsync(CoreWebView2BrowsingDataKinds.AllProfile);
            for (var i = tabs.Count - 1; i > 0; i--) CloseTab(i);
            tabs[0].Core.Navigate("about:blank");
        }
        else ClearProfileFolder();
        sessionSites.Clear();
        userSites.Clear();
    }

    /// <summary>浏览器还没启动过：直接删掉配置目录</summary>
    public static void ClearProfileFolder()
    {
        if (envTask != null) return;
        try
        {
            if (Directory.Exists(AppInfo.BrowserProfileDir)) Directory.Delete(AppInfo.BrowserProfileDir, true);
        }
        catch (Exception e) { Log.Error("删除内置浏览器数据失败：" + e.Message); throw; }
    }

    public static bool EnvStarted => envTask != null;

    public void Dispose()
    {
        disposed = true;
        active?.Cts.Cancel();
        authWait?.TrySetResult("deny");
        foreach (var c in queue) Post(c, Fail("内置浏览器已关闭"));
        queue.Clear();
        foreach (var t in tabs)
        {
            t.Dialog?.Let(d => Resolve(d, false, null));
            try { t.View.Dispose(); } catch { }
        }
        tabs.Clear();
    }
}

internal static class LetExt
{
    /// <summary>非空时执行</summary>
    public static void Let<T>(this T v, Action<T> a) where T : class => a(v);
}
