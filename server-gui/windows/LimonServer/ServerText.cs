using System.IO;
using System.Text;

namespace Limon;

/// <summary>limon-server 命令行的参数与输出解析（纯逻辑，单元测试覆盖）</summary>
internal static class ServerText
{
    public static List<string> RunArgs(string dataDir, int port, string publicHost)
    {
        var a = new List<string> { "run", "--stop-on-stdin-close", "--data-dir", dataDir, "--port", port.ToString() };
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

    /// <summary>
    /// limon-server status --json（server/src/service/mod.rs status_json）：服务是否安装、状态、客户端地址、初始化网址。
    /// 数据目录普通用户读不了时服务器改读安装目录的公开运行信息（不含初始化网址）。
    /// </summary>
    public sealed class Status
    {
        public bool Installed;
        public string State = "";
        public bool Autostart;
        public string Address = "", SetupUrl = "", DataDir = "";
        public bool InfoReadable;
        public long StartedAt;

        public bool Running => State == "running";

        public static Status Parse(string json)
        {
            var o = Json.Parse(json) as JObj ?? throw new FormatException("limon-server status --json 输出不是 JSON");
            var svc = o.ObjOrEmpty("service");
            return new Status
            {
                Installed = svc.Bool("installed"), State = svc.Str("state"), Autostart = svc.Bool("autostart"),
                Address = o.Str("address"), SetupUrl = o.Str("setup_url"), DataDir = o.Str("data_dir"), InfoReadable = o.Bool("run_info_readable"),
                StartedAt = o.Long("started_at"),
            };
        }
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
