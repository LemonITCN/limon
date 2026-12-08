namespace Limon;

/// <summary>
/// 登录后的全局状态：会话列表、worker、模型、未读数、事件流。界面各页从这里取数据、订阅变化。
/// 全部在界面线程上读写（事件流回调已由 EventSink 转到界面线程）。
/// </summary>
internal sealed class AppState
{
    public readonly Api Api;
    public JObj Me = new();
    public string TokenId = "";
    public readonly List<JObj> Sessions = new();
    public bool SessionsHasMore;
    public readonly Dictionary<string, JObj> Workers = new();
    public List<JObj> Models = new();
    /// <summary>我能用的智能体（GET /api/agents）</summary>
    public List<JObj> Agents = new();
    public int Unread;
    public string ConnState = "connecting";
    /// <summary>当前打开的会话（不在这个会话页时才弹系统通知）</summary>
    public string? OpenSessionId;

    public event Action? SessionsChanged;
    public event Action? WorkersChanged;
    public event Action? UnreadChanged;
    public event Action? ConnChanged;
    public event Action<string, JObj>? SessionEvent;
    public event Action<JObj>? SessionUpdated;
    public event Action<string>? SessionDeleted;
    public event Action<JObj>? NotificationArrived;
    public event Action? Locked;
    public event Action? Unauthorized;
    /// <summary>内置浏览器的一步（docs/browser.md 3.2）：browser_call 原样消息</summary>
    public event Action<JObj>? BrowserCall;
    /// <summary>browser_cancel 的 call_id</summary>
    public event Action<string>? BrowserCancel;

    /// <summary>AI 获取位置（docs/location.md）：location_call / location_cancel 在这里处理</summary>
    public readonly DeviceLocation Location;

    public AppState(Api api) { Api = api; Location = new DeviceLocation(api); }

    public JObj User => Me.ObjOrEmpty("user");
    public JObj Security => Me.ObjOrEmpty("security");
    /// <summary>单个附件上限（字节），服务器没给时按 100 MB</summary>
    public long MaxUploadBytes => (Me.Long("max_upload_mb") is > 0 and var mb ? mb : 100) * 1024 * 1024;

    public string DisplayName => User.Str("display_name") is { Length: > 0 } d ? d : User.Str("username");

    public async Task LoadMe()
    {
        Me = await Api.Get("/api/me");
        if (Me.Str("token_id").Length > 0) TokenId = Me.Str("token_id");
    }

    public async Task LoadAgents()
    {
        try { Agents = (await Api.GetList("/api/agents")).Objs().ToList(); }
        catch (ApiException) { }
        AgentsChanged?.Invoke();
    }

    public event Action? AgentsChanged;

    public JObj? Agent(string? id) => string.IsNullOrEmpty(id) ? null : Agents.FirstOrDefault(a => a.Str("id") == id);

    public async Task LoadAll()
    {
        await Task.WhenAll(LoadSessions(), LoadWorkers(), LoadModels(), LoadUnread(), LoadAgents());
    }

    public async Task LoadSessions(bool more = false)
    {
        var path = "/api/sessions?limit=50";
        if (more && Sessions.Count > 0) path += "&before=" + Sessions.Where(s => !s.Bool("pinned")).Select(s => s.Long("updated_at")).DefaultIfEmpty(0).Min();
        var list = (await Api.GetList(path)).Objs().ToList();
        if (!more) Sessions.Clear();
        foreach (var s in list)
        {
            var i = Sessions.FindIndex(x => x.Str("id") == s.Str("id"));
            if (i >= 0) Sessions[i] = s;
            else Sessions.Add(s);
        }
        SessionsHasMore = list.Count >= 50;
        SortSessions();
        SessionsChanged?.Invoke();
    }

    private void SortSessions()
    {
        Sessions.Sort((a, b) =>
        {
            var p = b.Bool("pinned").CompareTo(a.Bool("pinned"));
            return p != 0 ? p : b.Long("updated_at").CompareTo(a.Long("updated_at"));
        });
    }

    public async Task LoadWorkers()
    {
        var list = await Api.GetList("/api/workers");
        Workers.Clear();
        foreach (var w in list.Objs()) Workers[w.Str("id")] = w;
        WorkersChanged?.Invoke();
    }

    public event Action? ModelsChanged;

    public async Task LoadModels()
    {
        Models = (await Api.GetList("/api/models")).Objs().ToList();
        ModelsChanged?.Invoke();
    }

    public async Task LoadUnread()
    {
        var r = await Api.Get("/api/notifications?limit=1");
        SetUnread(r.Int("unread"));
    }

    public void SetUnread(int n)
    {
        Unread = Math.Max(0, n);
        UnreadChanged?.Invoke();
    }

    public string WorkerName(string id) => Workers.TryGetValue(id, out var w) ? w.Str("name") : "已移除的 worker";

    public JObj? Model(JObj? r) => r == null ? null : Models.FirstOrDefault(m => m.Str("provider_id") == r.Str("provider_id") && m.Str("model_id") == r.Str("model_id"));

    public JObj? Session(string id) => Sessions.FirstOrDefault(s => s.Str("id") == id);

    public void UpsertSession(JObj s)
    {
        var i = Sessions.FindIndex(x => x.Str("id") == s.Str("id"));
        if (i >= 0) Sessions[i] = s;
        else Sessions.Add(s);
        SortSessions();
        SessionsChanged?.Invoke();
        SessionUpdated?.Invoke(s);
    }

    public void RemoveSession(string id)
    {
        Sessions.RemoveAll(x => x.Str("id") == id);
        SessionsChanged?.Invoke();
        SessionDeleted?.Invoke(id);
    }

    // ---------- 事件流 ----------

    public void Connect()
    {
        Api.Client.ConnectEvents(new EventSink(OnWs, OnState));
    }

    public void Disconnect()
    {
        try { Api.Client.DisconnectEvents(); } catch { }
        Location.CancelAll();
    }

    private bool everConnected;

    /// <summary>PUT /api/me/browser {enabled}：登录后、每次连上事件流、改开关时调用</summary>
    public void ReportBrowser()
    {
        var on = Settings.Shared.BrowserEnabled;
        Ui.Run(async () =>
        {
            try { await Api.Put("/api/me/browser", Json.O("enabled", on)); }
            catch (ApiException e) { Log.Error("上报内置浏览器开关失败：" + e.Message); }
        });
    }

    /// <summary>PUT /api/me/location {enabled}：和内置浏览器开关同样的时机上报（docs/location.md 2.1）</summary>
    public void ReportLocation()
    {
        var on = Settings.Shared.LocationEnabled;
        Ui.Run(async () =>
        {
            try { await Api.Put("/api/me/location", Json.O("enabled", on)); }
            catch (ApiException e) { Log.Error("上报定位开关失败：" + e.Message); }
        });
    }

    private void OnState(string s)
    {
        ConnState = s;
        ConnChanged?.Invoke();
        switch (s)
        {
            case "connected":
                // 每次连上都把本机的内置浏览器开关报给服务器（记在这台设备的令牌上）
                ReportBrowser();
                ReportLocation();
                // 重连后补一次列表（断线期间的变化）
                if (everConnected) Ui.Run(async () => { try { await LoadAll(); } catch (ApiException) { } });
                everConnected = true;
                break;
            case "locked": Locked?.Invoke(); break;
            case "unauthorized": Unauthorized?.Invoke(); break;
        }
    }

    private void OnWs(string json)
    {
        if (Json.Parse(json) is not JObj m) return;
        switch (m.Str("type"))
        {
            case "hello":
                SetUnread(m.Int("unread"));
                break;
            case "event":
                SessionEvent?.Invoke(m.Str("session_id"), m.ObjOrEmpty("event"));
                break;
            case "session":
                UpsertSession(m.ObjOrEmpty("session"));
                break;
            case "session_deleted":
                RemoveSession(m.Str("session_id"));
                break;
            case "worker":
                var w = m.ObjOrEmpty("worker");
                Workers[w.Str("id")] = w;
                WorkersChanged?.Invoke();
                break;
            case "notification":
                var n = m.ObjOrEmpty("notification");
                if (!n.Bool("read")) SetUnread(Unread + 1);
                NotificationArrived?.Invoke(n);
                break;
            case "locked":
                Locked?.Invoke();
                break;
            case "browser_call":
                BrowserCall?.Invoke(m);
                break;
            case "browser_cancel":
                BrowserCancel?.Invoke(m.Str("call_id"));
                break;
            case "location_call":
                Location.OnCall(m);
                break;
            case "location_cancel":
                Location.OnCancel(m.Str("call_id"));
                break;
        }
    }
}
