using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Interop;
using System.Windows.Media;
using Microsoft.Win32;

namespace Limon;

/// <summary>
/// 配色（docs/ui.md 1）：主色柠檬黄 #FFE73C（上面的字 #1F2328），浅色下强调色用 #C9A800。
/// 界面构建时读取画刷；外观变化时由各应用重建界面（Theme.Changed）。三个 Windows 应用共用。
/// </summary>
internal static class Th
{
    public static bool Dark { get; private set; }

    /// <summary>外观设置：system / light / dark</summary>
    public static string Mode { get; private set; } = "system";

    public static event Action? Changed;

    private static readonly Dictionary<uint, SolidColorBrush> Cache = new();

    public static Color C(uint argb) => Color.FromArgb((byte)(argb >> 24), (byte)(argb >> 16), (byte)(argb >> 8), (byte)argb);

    public static SolidColorBrush B(uint argb)
    {
        if (Cache.TryGetValue(argb, out var b)) return b;
        b = new SolidColorBrush(C(argb));
        b.Freeze();
        Cache[argb] = b;
        return b;
    }

    public static Brush Bg => B(Dark ? 0xFF141618u : 0xFFFFFFFFu);
    public static Brush Bg2 => B(Dark ? 0xFF1C1F22u : 0xFFF5F6F7u);
    /// <summary>卡片、弹出层</summary>
    public static Brush Card => B(Dark ? 0xFF1C1F22u : 0xFFFFFFFFu);
    public static Brush Elevated => B(Dark ? 0xFF23272Bu : 0xFFFFFFFFu);
    public static Brush Sep => B(Dark ? 0xFF2A2E33u : 0xFFE6E8EBu);
    public static Brush Text => B(Dark ? 0xFFEDEEF0u : 0xFF1F2328u);
    public static Brush Text2 => B(Dark ? 0xFF9BA1A8u : 0xFF6B7280u);
    public static Brush Text3 => B(Dark ? 0xFF6E747Bu : 0xFF9AA0A8u);
    /// <summary>强调色（文字、图标、选中竖条）：深色用主色黄，浅色用深一点的 #C9A800</summary>
    public static Brush Accent => B(Dark ? 0xFFFFE73Cu : 0xFFC9A800u);
    /// <summary>主按钮底色与上面的字</summary>
    public static Brush Primary => B(0xFFFFE73Cu);
    public static Brush OnPrimary => B(0xFF1F2328u);
    public static Brush Success => B(0xFF5AD94Cu);
    public static Brush Danger => B(0xFFE5484Du);
    public static Brush Warning => B(0xFFF5A524u);
    public static Brush Hover => B(Dark ? 0x10FFFFFFu : 0x0A000000u);
    public static Brush Hover2 => B(Dark ? 0x1CFFFFFFu : 0x14000000u);
    public static Brush Selection => B(Dark ? 0x2EFFE73Cu : 0x33FFE73Cu);
    public static Brush InputBg => B(Dark ? 0xFF1C1F22u : 0xFFFFFFFFu);
    public static Brush Scrim => B(Dark ? 0x99000000u : 0x55000000u);
    public static Brush DangerSoft => B(Dark ? 0x33E5484Du : 0x1AE5484Du);
    public static Brush WarningSoft => B(Dark ? 0x26F5A524u : 0x1AF5A524u);

    public static readonly FontFamily UiFont = new("Segoe UI, Microsoft YaHei UI, Microsoft YaHei, SimSun");
    public static readonly FontFamily MonoFont = new("Cascadia Mono, Consolas, Microsoft YaHei UI, Microsoft YaHei");

    /// <summary>桌面正文字号（docs/ui.md：桌面 14）</summary>
    public const double FontSize = 14;

    public static void Apply(string mode)
    {
        Mode = mode is "light" or "dark" ? mode : "system";
        var dark = Mode switch { "dark" => true, "light" => false, _ => SystemIsDark() };
        var changed = dark != Dark;
        Dark = dark;
        Styles.ApplyColors();
        if (changed) Changed?.Invoke();
    }

    private static bool watching;

    /// <summary>跟随系统时，系统切换深浅色后重新应用</summary>
    public static void WatchSystem()
    {
        if (watching) return;
        watching = true;
        SystemEvents.UserPreferenceChanged += (_, e) =>
        {
            if (e.Category != UserPreferenceCategory.General || Mode != "system") return;
            Application.Current?.Dispatcher.BeginInvoke(new Action(() => Apply(Mode)));
        };
    }

    /// <summary>系统是不是深色模式（Windows 10 1809 起的「应用模式」）</summary>
    public static bool SystemIsDark()
    {
        try
        {
            using var k = Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize");
            if (k?.GetValue("AppsUseLightTheme") is int v) return v == 0;
        }
        catch { }
        return false;
    }

    [DllImport("dwmapi.dll")]
    private static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int value, int size);

    /// <summary>标题栏跟随深浅色（Windows 10 2004 起属性 20，更早是 19）</summary>
    public static void ApplyWindowFrame(Window w)
    {
        try
        {
            var h = new WindowInteropHelper(w).Handle;
            if (h == IntPtr.Zero) return;
            var v = Dark ? 1 : 0;
            if (DwmSetWindowAttribute(h, 20, ref v, sizeof(int)) != 0) DwmSetWindowAttribute(h, 19, ref v, sizeof(int));
        }
        catch { }
    }

    /// <summary>窗口的通用外观：背景、字体、标题栏</summary>
    public static void Setup(Window w)
    {
        w.Background = Bg;
        w.Foreground = Text;
        w.FontFamily = UiFont;
        w.FontSize = FontSize;
        TextOptionsSetup(w);
        if (new WindowInteropHelper(w).Handle != IntPtr.Zero) ApplyWindowFrame(w);
        else w.SourceInitialized += (_, _) => ApplyWindowFrame(w);
    }

    private static void TextOptionsSetup(Window w)
    {
        TextOptions.SetTextFormattingMode(w, TextFormattingMode.Display);
        TextOptions.SetTextRenderingMode(w, TextRenderingMode.ClearType);
        UseLayoutRounding(w);
    }

    private static void UseLayoutRounding(Window w)
    {
        w.UseLayoutRounding = true;
        w.SnapsToDevicePixels = true;
    }
}
