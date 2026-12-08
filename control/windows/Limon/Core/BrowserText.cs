namespace Limon;

/// <summary>
/// 内置浏览器（docs/browser.md）里不依赖 WPF / WebView2 的纯逻辑：地址检查、站点名、地址栏输入、工具到注入脚本命令的映射、
/// 截图像素与页面 CSS 像素的换算、标签列表文字。单元测试覆盖。
/// </summary>
internal static class BrowserText
{
    public const int MaxTabs = 8;
    public const int MaxShotSide = 1280;

    /// <summary>只允许 http / https / about:blank（docs/browser.md 3.5）</summary>
    public static bool Allowed(string url)
    {
        if (string.Equals(url, "about:blank", StringComparison.OrdinalIgnoreCase)) return true;
        if (!Uri.TryCreate(url, UriKind.Absolute, out var u)) return false;
        return u.Scheme == Uri.UriSchemeHttp || u.Scheme == Uri.UriSchemeHttps;
    }

    /// <summary>授权用的站点：主机名小写、去掉开头的 www.；不是 http(s) 时返回空（不需要授权）</summary>
    public static string Site(string url)
    {
        if (!Uri.TryCreate(url, UriKind.Absolute, out var u)) return "";
        if (u.Scheme != Uri.UriSchemeHttp && u.Scheme != Uri.UriSchemeHttps) return "";
        var h = u.Host.ToLowerInvariant().TrimEnd('.');
        if (h.StartsWith("www.", StringComparison.Ordinal)) h = h.Substring(4);
        return h;
    }

    /// <summary>
    /// 地址栏输入：带 http(s):// 的原样；像网址的（有点号、localhost、IP，可带端口与路径）补协议——localhost 与 IP 补 http，其余补 https；
    /// 其他（含空格、别的协议）返回 null。
    /// </summary>
    public static string? FromAddressBar(string input)
    {
        var s = input.Trim();
        if (s.Length == 0) return null;
        if (string.Equals(s, "about:blank", StringComparison.OrdinalIgnoreCase)) return "about:blank";
        if (s.StartsWith("http://", StringComparison.OrdinalIgnoreCase) || s.StartsWith("https://", StringComparison.OrdinalIgnoreCase))
            return Allowed(s) ? s : null;
        if (s.Any(char.IsWhiteSpace)) return null;
        if (s.Contains("://")) return null;
        var host = s.Split('/', '?', '#')[0];
        var bare = host.Contains(':') && !host.StartsWith("[", StringComparison.Ordinal) ? host.Substring(0, host.LastIndexOf(':')) : host;
        if (bare.Length == 0) return null;
        // 带冒号但冒号后不是端口号的（mailto:a、javascript:x）不是网址
        if (host.Contains(':') && !host.StartsWith("[", StringComparison.Ordinal) && !host.Substring(host.LastIndexOf(':') + 1).All(char.IsDigit)) return null;
        var local = bare.Equals("localhost", StringComparison.OrdinalIgnoreCase) || System.Net.IPAddress.TryParse(bare.Trim('[', ']'), out _);
        if (!local && !bare.Contains('.')) return null;
        var url = (local ? "http://" : "https://") + s;
        return Allowed(url) ? url : null;
    }

    /// <summary>工具名 → 注入脚本命令（get_text→text、fill_form→fill、press_key→press，其余同名；不在页面里执行的返回 null）</summary>
    public static string? Command(string tool) => tool switch
    {
        "snapshot" or "find" or "click" or "type" or "select" or "scroll" or "hover" or "evaluate" or "console" => tool,
        "get_text" => "text",
        "fill_form" => "fill",
        "press_key" => "press",
        _ => null,
    };

    /// <summary>做完要等页面稳定再附上新快照的写操作</summary>
    public static bool AppendsSnapshot(string tool) => tool is "click" or "type" or "fill_form" or "select" or "press_key" or "hover" or "scroll";

    /// <summary>
    /// 截图缩放：原始截图 srcW×srcH（设备像素）缩到长边 ≤ 1280。返回输出尺寸。
    /// </summary>
    public static (int w, int h) ShotSize(int srcW, int srcH)
    {
        var side = Math.Max(srcW, srcH);
        if (side <= MaxShotSide || side <= 0) return (Math.Max(1, srcW), Math.Max(1, srcH));
        var k = (double)MaxShotSide / side;
        return (Math.Max(1, (int)Math.Round(srcW * k)), Math.Max(1, (int)Math.Round(srcH * k)));
    }

    /// <summary>
    /// 一张截图上的像素怎么换回页面 CSS 像素：css = offset + px × factor。
    /// factor = 截图覆盖的 CSS 宽度 / 截图像素宽度。
    /// </summary>
    public readonly struct ShotMap
    {
        public readonly double Factor, OffsetX, OffsetY;

        public ShotMap(double factor, double offsetX, double offsetY)
        {
            Factor = factor;
            OffsetX = offsetX;
            OffsetY = offsetY;
        }

        public (double x, double y) ToCss(double px, double py) => (Math.Round(OffsetX + px * Factor, 1), Math.Round(OffsetY + py * Factor, 1));
    }

    /// <summary>还没截过图时按「假如现在截一张整页可见区域」推算：视口 CSS 宽 × dpr 是截图原始宽度</summary>
    public static ShotMap DefaultMap(double viewportCssW, double viewportCssH, double dpr)
    {
        var srcW = (int)Math.Round(viewportCssW * Math.Max(dpr, 0.1));
        var srcH = (int)Math.Round(viewportCssH * Math.Max(dpr, 0.1));
        var (w, _) = ShotSize(srcW, srcH);
        return new ShotMap(w > 0 ? viewportCssW / w : 1, 0, 0);
    }

    /// <summary>标签列表：「[编号] 标题 — 网址（当前）」，编号从 1 开始</summary>
    public static string TabList(IList<(string title, string url)> tabs, int current)
    {
        if (tabs.Count == 0) return "没有打开的标签页";
        var lines = new List<string>();
        for (var i = 0; i < tabs.Count; i++)
        {
            var t = tabs[i].title.Length > 0 ? tabs[i].title : "（无标题）";
            lines.Add($"[{i + 1}] {t} — {tabs[i].url}" + (i == current ? "（当前）" : ""));
        }
        return string.Join("\n", lines);
    }

    /// <summary>工具的中文标题（「AI 正在操作」条在没有 summary 时用），与服务器 agent/browser.rs 的 TOOLS 一致</summary>
    public static string Title(string tool) => tool switch
    {
        "navigate" => "浏览器打开网页",
        "tabs" => "浏览器标签页",
        "snapshot" => "查看网页",
        "find" => "在网页里查找",
        "get_text" => "读取网页文字",
        "screenshot" => "网页截图",
        "click" => "点击网页",
        "type" => "在网页输入",
        "fill_form" => "填写表单",
        "select" => "网页下拉选择",
        "press_key" => "网页按键",
        "scroll" => "滚动网页",
        "hover" => "鼠标悬停",
        "wait_for" => "等待网页",
        "evaluate" => "在网页执行脚本",
        "console" => "网页控制台",
        "dialog" => "处理网页弹窗",
        _ => "操作浏览器",
    };

    /// <summary>调用 ID 只允许字母数字、下划线、连字符（要拼进结果地址）</summary>
    public static bool ValidId(string id) => id.Length is > 0 and <= 128 && id.All(c => c is >= 'a' and <= 'z' or >= 'A' and <= 'Z' or >= '0' and <= '9' or '_' or '-');
}
