using System.IO;
using System.Reflection;

namespace Limon;

/// <summary>版本与目录。设置与令牌在 %APPDATA%\Limon，WebView2 数据与日志在 %LOCALAPPDATA%\Limon。</summary>
internal static class AppInfo
{
    public static readonly string Version = ReadVersion();

    private static string ReadVersion()
    {
        var info = Assembly.GetExecutingAssembly().GetCustomAttribute<AssemblyInformationalVersionAttribute>()?.InformationalVersion ?? "0.1.0";
        var plus = info.IndexOf('+');
        return plus > 0 ? info.Substring(0, plus) : info;
    }

    public static string BaseDir => AppDomain.CurrentDomain.BaseDirectory;

    public static string ExePath => Assembly.GetEntryAssembly()?.Location ?? IOPath.Combine(BaseDir, "Limon.exe");

    /// <summary>%APPDATA%\Limon（漫游：设置、加密的令牌）。环境变量 LIMON_CONTROL_DATA 可改（测试用）。</summary>
    public static string DataDir
    {
        get
        {
            var o = Environment.GetEnvironmentVariable("LIMON_CONTROL_DATA");
            if (!string.IsNullOrEmpty(o)) return o!;
            return IOPath.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "Limon");
        }
    }

    /// <summary>%LOCALAPPDATA%\Limon（本机：WebView2 用户数据、日志、下载的更新）</summary>
    public static string LocalDir
    {
        get
        {
            var o = Environment.GetEnvironmentVariable("LIMON_CONTROL_DATA");
            if (!string.IsNullOrEmpty(o)) return IOPath.Combine(o!, "local");
            return IOPath.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Limon");
        }
    }

    public static string WebViewDir => IOPath.Combine(LocalDir, "WebView2");

    /// <summary>内置浏览器的独立配置（Cookie、缓存、登录态），与对话区的 WebView2 数据分开</summary>
    public static string BrowserProfileDir => IOPath.Combine(LocalDir, "BrowserProfile");

    public static string ClientName => "windows/" + Version;

    public static void EnsureDirs()
    {
        try
        {
            Directory.CreateDirectory(DataDir);
            Directory.CreateDirectory(LocalDir);
        }
        catch { }
    }
}
