using System.IO;
using System.Windows;
using System.Windows.Controls;
using Microsoft.Web.WebView2.Core;
using Microsoft.Web.WebView2.Wpf;

namespace Limon;

/// <summary>
/// 对话区（docs/renderer.md）：WebView2 加载 Resources\renderer\renderer.html（虚拟主机 limon.renderer 映射到这个目录），
/// window.chrome.webview.postMessage 桥接。整个窗口共用一个 WebView2，切换会话时整体替换消息。
/// 拦截一切导航（只允许 renderer 自己）与新窗口；用户数据目录 %LOCALAPPDATA%\Limon\WebView2。
/// </summary>
internal sealed class ChatHost : IDisposable
{
    private const string Host = "limon.renderer";
    private const string Url = "https://" + Host + "/renderer.html";
    private readonly MainWindow w;
    private WebView2? view;
    private readonly Grid container = new();
    private readonly List<string> pending = new();
    private bool ready, disposed, visible = true;

    /// <summary>网页发来的消息（已解析）</summary>
    public event Action<JObj>? Message;

    /// <summary>网页就绪（首次加载、渲染进程崩溃后重新加载）：宿主要重新推主题与消息</summary>
    public event Action? Ready;

    public bool IsReady => ready;

    public ChatHost(MainWindow w)
    {
        this.w = w;
        container.Background = Th.Bg;
        Ui.Run(Init);
    }

    /// <summary>放进会话页的元素（WebView2 或者出错提示）</summary>
    public FrameworkElement Element
    {
        get
        {
            if (container.Parent is Panel p) p.Children.Remove(container);
            if (container.Parent is ContentControl cc) cc.Content = null;
            if (container.Parent is Decorator d) d.Child = null;
            return container;
        }
    }

    public static string RendererDir => IOPath.Combine(AppInfo.BaseDir, "Resources", "renderer");

    private async Task Init()
    {
        if (!File.Exists(IOPath.Combine(RendererDir, "renderer.html")))
        {
            container.Children.Add(K.Empty("alertCircle", "缺少对话渲染器 Resources\\renderer\\renderer.html，请重新安装 Limon"));
            return;
        }
        CoreWebView2Environment env;
        try
        {
            Directory.CreateDirectory(AppInfo.WebViewDir);
            env = await CoreWebView2Environment.CreateAsync(null, AppInfo.WebViewDir, new CoreWebView2EnvironmentOptions { Language = "zh-CN" });
        }
        catch (Exception e)
        {
            Log.Error("WebView2 初始化失败：" + e);
            container.Children.Add(K.Empty("alertCircle", "这台电脑没有 Microsoft Edge WebView2 运行库，对话内容无法显示。",
                K.Btn("下载 WebView2 运行库", () => Ui.OpenUrl("https://go.microsoft.com/fwlink/p/?LinkId=2124703"), "primary")));
            return;
        }
        if (disposed) return;
        view = new WebView2 { DefaultBackgroundColor = Th.Dark ? System.Drawing.Color.FromArgb(0x14, 0x16, 0x18) : System.Drawing.Color.White };
        view.Visibility = visible ? Visibility.Visible : Visibility.Hidden;
        // 文件拖到对话区上不让网页打开它（拖放上传在输入区）
        view.AllowExternalDrop = false;
        container.Children.Add(view);
        await view.EnsureCoreWebView2Async(env);
        if (disposed) return;
        var core = view.CoreWebView2;
        var s = core.Settings;
        s.AreDevToolsEnabled = false;
        s.IsStatusBarEnabled = false;
        s.IsZoomControlEnabled = false;
        s.AreHostObjectsAllowed = false;
        s.IsWebMessageEnabled = true;
        s.IsGeneralAutofillEnabled = false;
        s.IsPasswordAutosaveEnabled = false;
        s.AreDefaultContextMenusEnabled = true;
        core.SetVirtualHostNameToFolderMapping(Host, RendererDir, CoreWebView2HostResourceAccessKind.DenyCors);
        core.NavigationStarting += (_, e) =>
        {
            // 只允许加载渲染器自己；链接一律经 openLink 由宿主打开
            if (!e.Uri.StartsWith(Url, StringComparison.OrdinalIgnoreCase))
            {
                e.Cancel = true;
                Log.Info("拦截了对话区的导航：" + e.Uri);
            }
        };
        core.FrameNavigationStarting += (_, e) =>
        {
            // html 代码块预览 iframe 用 srcdoc（about:srcdoc），其他一律拦截
            if (!e.Uri.StartsWith("about:", StringComparison.OrdinalIgnoreCase) && !e.Uri.StartsWith("blob:", StringComparison.OrdinalIgnoreCase)) e.Cancel = true;
        };
        core.NewWindowRequested += (_, e) => e.Handled = true;
        core.DownloadStarting += (_, e) => e.Cancel = true;
        core.PermissionRequested += (_, e) => e.State = CoreWebView2PermissionState.Deny;
        core.WebMessageReceived += (_, e) =>
        {
            string text;
            try { text = e.TryGetWebMessageAsString(); }
            catch { return; }
            if (Json.Parse(text) is not JObj m) return;
            if (m.Str("type") == "ready")
            {
                ready = true;
                Flush();
                Ready?.Invoke();
                return;
            }
            Message?.Invoke(m);
        };
        core.ProcessFailed += (_, e) =>
        {
            Log.Error("对话区进程异常：" + e.ProcessFailedKind);
            ready = false;
            if (e.ProcessFailedKind is CoreWebView2ProcessFailedKind.RenderProcessExited or CoreWebView2ProcessFailedKind.RenderProcessUnresponsive) core.Reload();
        };
        core.Navigate(Url);
    }

    /// <summary>调用网页的 window.limon.&lt;方法&gt;(参数...)；网页还没就绪时排队</summary>
    public void Call(string method, params object?[] args)
    {
        var script = "window.limon && window.limon." + method + "(" + string.Join(",", args.Select(a => a is RawJson r ? r.Text : Json.Stringify(a))) + ")";
        if (!ready || view?.CoreWebView2 == null)
        {
            pending.Add(script);
            return;
        }
        Exec(script);
    }

    /// <summary>已经是 JSON 文本的参数（直接拼进脚本）</summary>
    public sealed class RawJson
    {
        public readonly string Text;
        public RawJson(string t) { Text = t; }
    }

    private void Exec(string script)
    {
        try { _ = view!.CoreWebView2.ExecuteScriptAsync(script); }
        catch (Exception e) { Log.Error("执行对话区脚本失败：" + e.Message); }
    }

    private void Flush()
    {
        var list = pending.ToList();
        pending.Clear();
        foreach (var s in list) Exec(s);
    }

    /// <summary>清掉排队的调用（切换会话时，旧会话的排队内容不要了）</summary>
    public void ClearPending() => pending.Clear();

    public void ApplyTheme() => Call("setTheme", Json.O("dark", Th.Dark, "platform", "windows", "fontSize", Th.FontSize, "compact", false));

    /// <summary>浮层盖在对话区上时把 WebView2 藏起来（它是独立的子窗口，WPF 元素盖不住）</summary>
    public void SetVisible(bool v)
    {
        visible = v;
        if (view != null) view.Visibility = v ? Visibility.Visible : Visibility.Hidden;
    }

    public void Focus() => view?.Focus();

    public void Dispose()
    {
        disposed = true;
        try { view?.Dispose(); } catch { }
        view = null;
    }
}
