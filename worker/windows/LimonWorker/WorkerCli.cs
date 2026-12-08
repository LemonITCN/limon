using System.IO;
using System.Net.Http;
using System.Text;

namespace Limon;

/// <summary>limon-worker status --json 的结果（worker/cli/src/main.rs status_value）</summary>
internal sealed class WorkerStatus
{
    public string Version = "";
    public bool Joined;
    public string Server = "", Name = "";
    public string LocalMaxPermission = "full";
    /// <summary>null 没装；user 登录后自启；system 开机无头</summary>
    public string? Service;
    public bool Running;
    public bool Connected;
    public string LastError = "";
    public string DataDir = "";
    public bool HasGui;
    public string? ServerMaxPermission;
    public int PendingChanges;
    public List<JObj> Mcp = new();
    /// <summary>自动升级开关（配置 auto_update，默认打开；docs/worker-update.md）</summary>
    public bool AutoUpdate = true;
    /// <summary>cli / macos_app / windows_app / linux_deb / managed</summary>
    public string InstallKind = "";
    /// <summary>升级状态 live.update：state、latest、error…；服务没运行时为空</summary>
    public JObj Update = new();
    /// <summary>空闲了多少秒；正在执行工具调用或服务没运行时为 null</summary>
    public double? IdleSecs;
    public int RunningTools;

    public static WorkerStatus Parse(string json)
    {
        var o = Json.Parse(json) as JObj ?? throw new FormatException("limon-worker 输出不是 JSON");
        var s = new WorkerStatus
        {
            Version = o.Str("version"), Joined = o.Bool("joined"), Server = o.Str("server"), Name = o.Str("name"),
            LocalMaxPermission = o.Str("local_max_permission", "full"), Service = o["service"] as string, Running = o.Bool("running"),
            DataDir = o.Str("data_dir"), HasGui = o.Bool("has_gui"), AutoUpdate = o.Bool("auto_update", true), InstallKind = o.Str("install_kind"),
        };
        if (o.Obj("live") is { } live)
        {
            var st = live.ObjOrEmpty("status");
            s.Connected = st.Bool("connected");
            s.LastError = st.Str("last_error");
            s.ServerMaxPermission = st["server_max_permission"] as string;
            s.PendingChanges = live.Int("pending_changes");
            s.Mcp = live.ArrOrEmpty("mcp").Objs().ToList();
            if (s.DataDir.Length == 0) s.DataDir = live.Str("data_dir");
            s.Update = live.ObjOrEmpty("update");
            s.IdleSecs = live["idle_secs"] is null ? null : live.Num("idle_secs");
            s.RunningTools = st.Int("running_tools");
        }
        return s;
    }

    public string UpdateState => Update.Str("state");

    /// <summary>升级状态里的新版本（没有为空）</summary>
    public string Latest => Update.Str("latest");

    /// <summary>有新版本：latest 不为空且已下载好或正在下载</summary>
    public bool HasNewVersion => Latest.Length > 0 && UpdateState is "ready" or "downloading";

    /// <summary>正在检查、下载或升级（界面刷快一点）</summary>
    public bool UpdateBusy => UpdateState is "checking" or "downloading" or "installing";

    /// <summary>托盘提示与状态行的文字</summary>
    public string Summary
    {
        get
        {
            if (!Joined) return "还没有加入服务器";
            if (!Running) return Service == null ? "没有运行（未设为登录时启动）" : "服务没有运行";
            if (Connected) return "已连接服务器";
            return LastError.Length > 0 ? "未连接：" + LastError : "正在连接服务器…";
        }
    }
}

/// <summary>调用同目录的 limon-worker.exe（docs/client-dev.md：有头版界面调用它的命令行）</summary>
internal static class WorkerCli
{
    public static string Exe => IOPath.Combine(AppDomain.CurrentDomain.BaseDirectory, "limon-worker.exe");

    public static Task<ProcResult> Run(params string[] args) => Proc.Run(Exe, args, 120_000);

    private static async Task<string> Ok(params string[] args)
    {
        var r = await Run(args);
        if (!r.Ok) throw new Exception(r.Message);
        return r.Out.Trim();
    }

    public static async Task<WorkerStatus> Status()
    {
        var r = await Proc.Run(Exe, new[] { "status", "--json" }, 20_000);
        if (!r.Ok) throw new Exception(r.Message);
        return WorkerStatus.Parse(r.Out);
    }

    public static Task<string> Join(string code, string name) => name.Trim().Length > 0 ? Ok("join", code.Trim(), "--name", name.Trim()) : Ok("join", code.Trim());

    public static Task<string> Leave() => Ok("leave");

    /// <summary>登录时启动：当前用户登录后运行的计划任务（能截屏、操作鼠标键盘）</summary>
    public static Task<string> InstallService() => Ok("install-service");

    public static Task<string> UninstallService() => Ok("uninstall-service");

    public static Task<string> RestartService() => Ok("restart-service");

    public static Task<string> SetPermission(string level) => Ok("permission", level);

    public static Task<string> Logs() => Ok("logs");

    /// <summary>自动升级开关（改配置文件，服务下次判断时生效）</summary>
    public static Task<string> SetAutoUpdate(bool on) => Ok("auto-update", on ? "on" : "off");

    public static Task<string> McpRemove(string id) => Ok("mcp", "rm", id);

    public static Task<string> McpEnable(string id, bool on) => Ok("mcp", on ? "enable" : "disable", id);

    /// <summary>mcp add 的参数：limon-worker mcp add 名字 [--url U] [--header K=V]… [--env K=V]… [--cwd D] [--trusted] -- 命令 参数…</summary>
    public static List<string> AddArgs(JObj m)
    {
        var a = new List<string> { "mcp", "add", m.Str("name") };
        if (m.Str("transport") == "http")
        {
            a.Add("--url");
            a.Add(m.Str("url"));
            foreach (var h in m.ArrOrEmpty("headers").Objs())
            {
                a.Add("--header");
                a.Add(h.Str("key") + "=" + h.Str("value"));
            }
        }
        if (m.Bool("trusted")) a.Add("--trusted");
        if (m.Str("transport") != "http")
        {
            foreach (var e in m.ArrOrEmpty("env").Objs())
            {
                a.Add("--env");
                a.Add(e.Str("key") + "=" + e.Str("value"));
            }
            if (m.Str("cwd").Length > 0)
            {
                a.Add("--cwd");
                a.Add(m.Str("cwd"));
            }
            a.Add("--");
            a.Add(m.Str("command"));
            a.AddRange(m.Strs("args"));
        }
        return a;
    }

    public static Task<string> McpAdd(JObj m) => Ok(AddArgs(m).ToArray());

    // ---------- 本机控制接口（服务运行时；mcp list --json 拿不到环境变量、请求头等完整配置） ----------

    private static readonly HttpClient Http = new(new HttpClientHandler { UseProxy = false }) { Timeout = TimeSpan.FromSeconds(10) };

    private static (int port, string token)? Control(string dataDir)
    {
        try
        {
            if (Json.Parse(File.ReadAllText(IOPath.Combine(dataDir, "control.json"))) is JObj o && o.Int("port") > 0) return (o.Int("port"), o.Str("token"));
        }
        catch { }
        return null;
    }

    private static async Task<object?> Call(string dataDir, HttpMethod method, string path, object? body = null)
    {
        var c = Control(dataDir) ?? throw new Exception("worker 服务没有在运行");
        var req = new HttpRequestMessage(method, $"http://127.0.0.1:{c.port}{path}");
        req.Headers.TryAddWithoutValidation("Authorization", "Bearer " + c.token);
        if (body != null) req.Content = new StringContent(Json.Stringify(body), Encoding.UTF8, "application/json");
        HttpResponseMessage resp;
        try { resp = await Http.SendAsync(req); }
        catch (Exception) { throw new Exception("worker 服务没有在运行"); }
        var text = await resp.Content.ReadAsStringAsync();
        if (!resp.IsSuccessStatusCode)
        {
            // 出错时控制接口回 {error}，有就显示它
            var msg = Json.TryParse(text, out var ev) && ev is JObj eo ? eo.Str("error") : "";
            throw new Exception(msg.Length > 0 ? msg : $"worker 服务返回 {(int)resp.StatusCode}");
        }
        return Json.TryParse(text, out var v) ? v : null;
    }

    /// <summary>完整的 MCP 配置（含环境变量、请求头、工作目录、信任）：服务运行时取控制接口，否则读本地缓存 mcp.json</summary>
    public static async Task<List<JObj>> McpFull(string dataDir)
    {
        try
        {
            if (await Call(dataDir, HttpMethod.Get, "/mcp") is JArr a) return a.Objs().ToList();
        }
        catch { }
        var r = await Run("mcp", "list", "--json");
        if (r.Ok && Json.TryParse(r.Out, out var v) && v is JArr arr) return arr.Objs().ToList();
        return new List<JObj>();
    }

    // ---------- 内置浏览器（docs/worker-browser.md；服务运行时走控制接口） ----------

    /// <summary>{status:{enabled, engine, headed, can_show, running}, always_sites, profile_dir}；服务没运行时抛异常</summary>
    public static async Task<JObj> Browser(string dataDir) => await Call(dataDir, HttpMethod.Get, "/browser") as JObj ?? new JObj();

    /// <summary>改「允许 AI 使用浏览器」/「显示浏览器窗口」：body 只带要改的 enabled、headed</summary>
    public static async Task<JObj> BrowserSet(string dataDir, JObj body) => await Call(dataDir, HttpMethod.Put, "/browser", body) as JObj ?? new JObj();

    /// <summary>从「一直允许的网站」里删掉一个</summary>
    public static async Task<JObj> BrowserRemoveSite(string dataDir, string site) => await Call(dataDir, HttpMethod.Delete, "/browser/sites/" + Uri.EscapeDataString(site)) as JObj ?? new JObj();

    /// <summary>清除浏览器数据（Cookie、缓存、登录状态）</summary>
    public static Task BrowserClear(string dataDir) => Call(dataDir, HttpMethod.Post, "/browser/clear");

    // ---------- 升级（docs/worker-update.md 第 3 节） ----------

    /// <summary>检查更新（check）：只检查下载，按自动规则换；立即升级：马上换。服务没运行时抛「worker 服务没有在运行」</summary>
    public static Task Update(string dataDir, bool check) => Call(dataDir, HttpMethod.Post, "/update", Json.O("check", check));

    /// <summary>编辑：服务运行时 PUT 控制接口（整体替换）；没运行时用 mcp edit（记为待同步）</summary>
    public static async Task McpUpdate(string dataDir, string id, JObj input)
    {
        if (Control(dataDir) != null)
        {
            try
            {
                await Call(dataDir, new HttpMethod("PUT"), "/mcp/" + Uri.EscapeDataString(id), input);
                return;
            }
            catch { }
        }
        await Ok(EditArgs(id, input).ToArray());
    }

    /// <summary>mcp edit 的参数（服务没运行时用；环境变量、请求头为空时命令行保留原值，清空要等服务运行时走控制接口）</summary>
    public static List<string> EditArgs(string id, JObj m)
    {
        var a = new List<string> { "mcp", "edit", id, "--rename", m.Str("name"), "--trusted", m.Bool("trusted") ? "true" : "false" };
        if (m.Str("transport") == "http")
        {
            a.Add("--url");
            a.Add(m.Str("url"));
            foreach (var h in m.ArrOrEmpty("headers").Objs())
            {
                a.Add("--header");
                a.Add(h.Str("key") + "=" + h.Str("value"));
            }
            return a;
        }
        foreach (var e in m.ArrOrEmpty("env").Objs())
        {
            a.Add("--env");
            a.Add(e.Str("key") + "=" + e.Str("value"));
        }
        if (m.Str("cwd").Length > 0)
        {
            a.Add("--cwd");
            a.Add(m.Str("cwd"));
        }
        a.Add("--");
        a.Add(m.Str("command"));
        a.AddRange(m.Strs("args"));
        return a;
    }
}
