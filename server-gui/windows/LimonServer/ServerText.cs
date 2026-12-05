using System.IO;
using System.Text;

namespace Limon;

/// <summary>limon-server 命令行的参数与输出解析（纯逻辑，单元测试覆盖）</summary>
internal static class ServerText
{
    public static List<string> RunArgs(string dataDir, int port, string publicHost)
    {
        var a = new List<string> { "run", "--data-dir", dataDir, "--port", port.ToString() };
        if (publicHost.Trim().Length > 0)
        {
            a.Add("--public-host");
            a.Add(publicHost.Trim());
        }
        return a;
    }

    /// <summary>装成系统服务的参数（端口、对外地址写进服务；没写的沿用上次）</summary>
    public static List<string> InstallArgs(int port, string publicHost)
    {
        var a = new List<string> { "install-service", "--port", port.ToString() };
        if (publicHost.Trim().Length > 0)
        {
            a.Add("--public-host");
            a.Add(publicHost.Trim());
        }
        return a;
    }

    /// <summary>数据目录里的 run-info.json：pid、version、started_at、address、setup_url</summary>
    public static JObj? ReadRunInfo(string dataDir)
    {
        try { return Json.Parse(File.ReadAllText(IOPath.Combine(dataDir, "run-info.json"))) as JObj; }
        catch { return null; }
    }

    /// <summary>从命令输出里取客户端地址与初始化网址（server/src/service/mod.rs print_addresses）</summary>
    public static (string? address, string? setupUrl) ParseAddresses(string output)
    {
        string? addr = null, setup = null;
        foreach (var raw in output.Split('\n'))
        {
            var l = raw.Trim();
            const string a = "客户端填写的服务器地址：";
            var i = l.IndexOf(a, StringComparison.Ordinal);
            if (i >= 0) addr = l.Substring(i + a.Length).Trim();
            var u = l.IndexOf("https://", StringComparison.Ordinal);
            if (u >= 0 && l.IndexOf("/setup#", StringComparison.Ordinal) > 0)
            {
                var end = l.IndexOfAny(new[] { ' ', '（', '(' }, u);
                setup = end > u ? l.Substring(u, end - u) : l.Substring(u);
            }
        }
        return (addr, setup);
    }

    /// <summary>客户端地址 host:port#sha256-… → 管理网页 https://host:port/</summary>
    public static string AdminUrl(string address)
    {
        var a = address;
        var hash = a.IndexOf('#');
        if (hash >= 0) a = a.Substring(0, hash);
        return "https://" + a.Trim() + "/";
    }

    public static string StripAnsi(string s)
    {
        if (s.IndexOf('\x1b') < 0) return s;
        var sb = new StringBuilder(s.Length);
        for (var i = 0; i < s.Length; i++)
        {
            if (s[i] == '\x1b' && i + 1 < s.Length && s[i + 1] == '[')
            {
                i += 2;
                while (i < s.Length && !(s[i] >= '@' && s[i] <= '~')) i++;
                continue;
            }
            sb.Append(s[i]);
        }
        return sb.ToString();
    }
}
