namespace Limon;

/// <summary>服务器或网络错误：Message 直接给用户看（docs/client-dev.md）</summary>
internal sealed class ApiException : Exception
{
    public int Status;
    public string Code;

    public ApiException(int status, string code, string message) : base(message)
    {
        Status = status;
        Code = code;
    }
}

/// <summary>
/// 内核 LimonClient 的薄封装：JSON 文本 ↔ JObj / JArr，异常统一成 ApiException。
/// 返回 unauthorized / locked / password_change_required 时触发 AuthProblem，由主窗口切到登录页 / 解锁页 / 改密码页。
/// </summary>
internal sealed class Api : IDisposable
{
    public readonly LimonClient Client;
    public event Action<string>? AuthProblem;

    public Api(string server)
    {
        try { Client = new LimonClient(server, AppInfo.ClientName); }
        catch (Exception e) { throw Map(e); }
    }

    public string Server => Client.ServerAddress();

    public void SetToken(string? token) => Client.SetToken(token);

    public static ApiException Map(Exception e)
    {
        switch (e)
        {
            case ApiException a: return a;
            case LimonException.Api a: return new ApiException(a.@status, a.@code, a.@reason);
            case LimonException.Network n: return new ApiException(0, "network", n.@reason);
            case LimonException.Invalid i: return new ApiException(0, "invalid", i.@reason);
            case DllNotFoundException or BadImageFormatException or TypeInitializationException or EntryPointNotFoundException:
                return new ApiException(0, "core", "内核 limon_client.dll 加载失败，请重新安装 Limon（" + (e.InnerException ?? e).Message + "）");
            default: return new ApiException(0, "internal", e.Message);
        }
    }

    private ApiException Report(Exception e)
    {
        var a = Map(e);
        if (a.Code is "unauthorized" or "locked" or "password_change_required") AuthProblem?.Invoke(a.Code);
        return a;
    }

    public async Task<object?> Call(string method, string path, object? body = null)
    {
        string text;
        try { text = await Client.Request(method, path, body == null ? null : Json.Stringify(body)); }
        catch (Exception e) { throw Report(e); }
        if (string.IsNullOrWhiteSpace(text)) return null;
        return Json.TryParse(text, out var v) ? v : text;
    }

    public async Task<JObj> Obj(string method, string path, object? body = null) => await Call(method, path, body) as JObj ?? new JObj();

    public async Task<JArr> Arr(string method, string path, object? body = null) => await Call(method, path, body) as JArr ?? new JArr();

    public Task<JObj> Get(string path) => Obj("GET", path);

    public Task<JArr> GetList(string path) => Arr("GET", path);

    public Task<JObj> Post(string path, object? body = null) => Obj("POST", path, body ?? new JObj());

    public Task<JObj> Put(string path, object body) => Obj("PUT", path, body);

    public Task<JObj> Patch(string path, object body) => Obj("PATCH", path, body);

    public Task<object?> Delete(string path) => Call("DELETE", path);

    public async Task<byte[]> Download(string path)
    {
        try { return await Client.Download(path); }
        catch (Exception e) { throw Report(e); }
    }

    public async Task<JObj> Upload(string name, string mime, byte[] data)
    {
        try { return Json.Parse(await Client.Upload(name, mime, data)) as JObj ?? new JObj(); }
        catch (Exception e) { throw Report(e); }
    }

    /// <summary>上传并报告进度（回调在界面线程上，sent / total 字节）</summary>
    public async Task<JObj> Upload(string name, string mime, byte[] data, Action<long, long> progress)
    {
        try { return Json.Parse(await Client.UploadWithProgress(name, mime, data, new ProgressSink(progress))) as JObj ?? new JObj(); }
        catch (Exception e) { throw Report(e); }
    }

    /// <summary>二进制请求（Skill 附件、导入导出 zip）</summary>
    public async Task<byte[]> Bytes(string method, string path, byte[]? body = null, string contentType = "application/octet-stream")
    {
        try { return await Client.RequestBytes(method, path, body ?? new byte[0], contentType); }
        catch (Exception e) { throw Report(e); }
    }

    public void Dispose()
    {
        try { Client.DisconnectEvents(); } catch { }
        try { Client.Dispose(); } catch { }
    }

    /// <summary>地址格式检查（内核 normalizeServerAddress）</summary>
    public static string Normalize(string s)
    {
        try { return LimonClientMethods.NormalizeServerAddress(s.Trim()); }
        catch (Exception e) { throw Map(e); }
    }
}

/// <summary>上传进度回调：内核线程上来，节流后转到界面线程</summary>
internal sealed class ProgressSink : ProgressListener
{
    private readonly Action<long, long> cb;
    private long lastTick;

    public ProgressSink(Action<long, long> cb) { this.cb = cb; }

    public void OnProgress(ulong sent, ulong total)
    {
        var now = Environment.TickCount;
        if (sent < total && now - Interlocked.Read(ref lastTick) < 80) return;
        Interlocked.Exchange(ref lastTick, now);
        Ui.Post(() => cb((long)sent, (long)total));
    }
}

/// <summary>事件流回调：内核线程上来，转到界面线程</summary>
internal sealed class EventSink : EventListener
{
    private readonly Action<string> onEvent;
    private readonly Action<string> onState;

    public EventSink(Action<string> onEvent, Action<string> onState)
    {
        this.onEvent = onEvent;
        this.onState = onState;
    }

    public void OnEvent(string json) => Ui.Post(() => onEvent(json));

    public void OnState(string state) => Ui.Post(() => onState(state));
}
