using System.Diagnostics;
using System.Text;
using Limon;
using Org.BouncyCastle.Crypto.Generators;
using Org.BouncyCastle.Crypto.Parameters;
using Org.BouncyCastle.Crypto.Signers;
using Org.BouncyCastle.Security;

namespace Limon.Tests;

public class JsonTests
{
    [Fact]
    public void ParsesServerSession()
    {
        var s = (JObj)Json.Parse("""{"id":"a","title":"测试\u4f1a话","model":{"provider_id":"p","model_id":"m"},"workers":["w1","w2"],"pinned":true,"updated_at":1764900000123,"pending_confirm":null}""")!;
        Assert.Equal("测试会话", s.Str("title"));
        Assert.Equal(new List<string> { "w1", "w2" }, s.Strs("workers"));
        Assert.True(s.Bool("pinned"));
        Assert.Equal(1764900000123L, s.Long("updated_at"));
        Assert.Null(s.Obj("pending_confirm"));
        Assert.Equal("m", s.ObjOrEmpty("model").Str("model_id"));
        Assert.Equal("", s.Str("missing"));
    }

    [Fact]
    public void RoundTripEscapes()
    {
        var o = Json.O("text", "引号\"反斜杠\\换行\n制表\t\u2028", "n", 12, "b", false, "arr", Json.A(1, "x", null));
        var back = (JObj)Json.Parse(o.ToString())!;
        Assert.True(Json.DeepEquals(o, back));
        Assert.Contains("\\u2028", o.ToString());
    }

    [Fact]
    public void ParsesReasoningEffort()
    {
        var m = (JObj)Json.Parse("""{"provider_id":"p","model_id":"m","efforts":["low","high","max"]}""")!;
        Assert.Equal(new List<string> { "low", "high", "max" }, Fmt.Efforts(m));
        var old = (JObj)Json.Parse("""{"provider_id":"p","model_id":"m"}""")!;
        Assert.Empty(Fmt.Efforts(old));
        Assert.Empty(Fmt.Efforts(null));
        var s = (JObj)Json.Parse("""{"id":"a","reasoning_effort":"high"}""")!;
        Assert.Equal("high", s.Str("reasoning_effort"));
        Assert.Equal("", ((JObj)Json.Parse("""{"id":"a"}""")!).Str("reasoning_effort"));
        Assert.Equal("high", Fmt.ClampEffort("high", Fmt.Efforts(m)));
        Assert.Equal("", Fmt.ClampEffort("medium", Fmt.Efforts(m)));
        Assert.Equal("", Fmt.ClampEffort("high", Fmt.Efforts(old)));
        Assert.Equal("模型默认", Fmt.EffortLabel(""));
        Assert.Equal("很高", Fmt.EffortLabel("xhigh"));
        Assert.Equal("turbo", Fmt.EffortLabel("turbo"));
    }

    [Fact]
    public void BadJsonThrows() => Assert.ThrowsAny<FormatException>(() => Json.Parse("{\"a\":"));
}

/// <summary>交互组件（docs/ui-components.md）：作答请求、带 ui / ui_answer 的消息原样透传给渲染器</summary>
public class UiComponentTests
{
    [Fact]
    public void ParsesUiAnswerAndBuildsRequest()
    {
        var m = (JObj)Json.Parse("""{"type":"uiAnswer","id":"ui_01JD-x9","value":{"choice":"wed_pm","note":"下午\n两点","n":3,"tags":["a",null,true]}}""")!;
        var a = UiAnswer.Parse(m);
        Assert.NotNull(a);
        Assert.Equal("ui_01JD-x9", a!.Value.id);
        Assert.Equal("/api/sessions/s-1/ui/ui_01JD-x9/answer", UiAnswer.Path("s-1", a.Value.id));
        // 请求体 {value}，value 原样转发
        var body = (JObj)Json.Parse(Json.Stringify(UiAnswer.Body(a.Value.value)))!;
        Assert.Equal(new[] { "value" }, body.Select(kv => kv.Key).ToArray());
        Assert.True(Json.DeepEquals(m["value"], body["value"]));
    }

    [Fact]
    public void UiAnswerScalarAndNullValues()
    {
        var s = UiAnswer.Parse((JObj)Json.Parse("""{"type":"uiAnswer","id":"ui_a","value":"确认"}""")!);
        Assert.Equal("""{"value":"确认"}""", Json.Stringify(UiAnswer.Body(s!.Value.value)));
        var b = UiAnswer.Parse((JObj)Json.Parse("""{"type":"uiAnswer","id":"ui_b","value":false}""")!);
        Assert.Equal("""{"value":false}""", Json.Stringify(UiAnswer.Body(b!.Value.value)));
        var n = UiAnswer.Parse((JObj)Json.Parse("""{"type":"uiAnswer","id":"ui_c"}""")!);
        Assert.Equal("""{"value":null}""", Json.Stringify(UiAnswer.Body(n!.Value.value)));
    }

    [Fact]
    public void UiAnswerFailReasons()
    {
        Assert.Equal("这个组件已经作答过了", UiAnswer.FailReason("already_answered", "这个组件已经作答过了"));
        Assert.Equal("连不上服务器（端口没开或服务器没运行）", UiAnswer.FailReason("network", "连不上服务器（端口没开或服务器没运行）"));
        Assert.Equal("网络出错，没有提交成功，请稍后再试", UiAnswer.FailReason("network", "网络错误：error sending request for url (https://127.0.0.1:18443/api/sessions/s/ui/ui_a/answer)"));
        Assert.Equal("提交失败，请稍后再试", UiAnswer.FailReason("internal", ""));
    }

    [Fact]
    public void RejectsBadUiAnswer()
    {
        Assert.Null(UiAnswer.Parse((JObj)Json.Parse("""{"type":"confirm","id":"ui_a","value":1}""")!));
        Assert.Null(UiAnswer.Parse((JObj)Json.Parse("""{"type":"uiAnswer","id":"","value":1}""")!));
        Assert.Null(UiAnswer.Parse((JObj)Json.Parse("""{"type":"uiAnswer","id":"../confirm","value":1}""")!));
        Assert.Null(UiAnswer.Parse((JObj)Json.Parse("""{"type":"uiAnswer","id":"ui_a?x=1","value":1}""")!));
    }

    [Fact]
    public void MessagesWithUiPassThroughUnchanged()
    {
        // 服务器的组件消息与作答后的用户消息：客户端以原始 JSON 保存，setMessages / upsertMessage / event 都原样序列化给渲染器
        const string raw = """
            [{"id":"m1","seq":7,"role":"assistant","text":"","created_at":1764900000123,
              "ui":{"id":"ui_x","key":"pick","interactive":true,"answer":{"choice":"wed_pm"},"answer_text":"周三下午","answered_at":1764900000999,
                    "component":{"type":"choice","title":"选个时间","options":[{"value":"wed_pm","label":"周三下午"},{"value":"thu_am","label":"周四上午","disabled":false}],
                                 "extra":{"nested":[1,2.5,"三",null,{"deep":true}]}}}},
             {"id":"m2","seq":8,"role":"user","text":"选了：周三下午","ui_answer":{"ui_id":"ui_x","value":{"choice":"wed_pm"}}}]
            """;
        var list = ((JArr)Json.Parse(raw)!).Objs().ToList();
        var sent = Json.Parse(Json.Stringify(Json.A(list)));
        Assert.True(Json.DeepEquals(Json.Parse(raw), sent));
        var ev = (JObj)Json.Parse("""{"kind":"message","message":""" + Json.Stringify(list[1]) + "}")!;
        Assert.Equal("ui_x", ((JObj)Json.Parse(Json.Stringify(ev))!).ObjOrEmpty("message").ObjOrEmpty("ui_answer").Str("ui_id"));
        Assert.Equal("周三下午", list[0].ObjOrEmpty("ui").Str("answer_text"));
    }
}

public class FmtTests
{
    private static readonly DateTime Now = new(2026, 12, 5, 15, 30, 0, DateTimeKind.Local);

    private static long Ms(DateTime d) => Fmt.ToMs(d);

    [Fact]
    public void TimeFormats()
    {
        Assert.Equal("09:05", Fmt.Time(Ms(new DateTime(2026, 12, 5, 9, 5, 0)), Now));
        Assert.Equal("昨天 23:59", Fmt.Time(Ms(new DateTime(2026, 12, 4, 23, 59, 0)), Now));
        Assert.Equal("3月1日", Fmt.Time(Ms(new DateTime(2026, 3, 1, 8, 0, 0)), Now));
        Assert.Equal("2025年12月31日", Fmt.Time(Ms(new DateTime(2025, 12, 31, 8, 0, 0)), Now));
        Assert.Equal("", Fmt.Time(0, Now));
    }

    [Fact]
    public void Groups()
    {
        Assert.Equal("今天", Fmt.Group(Ms(new DateTime(2026, 12, 5, 0, 1, 0)), Now));
        Assert.Equal("昨天", Fmt.Group(Ms(new DateTime(2026, 12, 4, 12, 0, 0)), Now));
        Assert.Equal("7 天内", Fmt.Group(Ms(new DateTime(2026, 11, 29, 12, 0, 0)), Now));
        Assert.Equal("更早", Fmt.Group(Ms(new DateTime(2026, 11, 28, 12, 0, 0)), Now));
    }

    [Fact]
    public void LastSeen()
    {
        Assert.Equal("刚刚", Fmt.LastSeen(Ms(Now.AddSeconds(-20)), Now));
        Assert.Equal("12 分钟前", Fmt.LastSeen(Ms(Now.AddMinutes(-12)), Now));
        Assert.Equal("3 小时前", Fmt.LastSeen(Ms(Now.AddHours(-3)), Now));
        Assert.Equal("从未在线", Fmt.LastSeen(0, Now));
    }

    [Fact]
    public void Sizes()
    {
        Assert.Equal("512 B", Fmt.Size(512));
        Assert.Equal("1.5 KB", Fmt.Size(1536));
        Assert.Equal("10 MB", Fmt.Size(10 << 20));
    }

    [Fact]
    public void ScheduleTexts()
    {
        Assert.Equal("每天 09:00", Fmt.Schedule(Json.O("kind", "cron", "expr", "0 9 * * *")));
        Assert.Equal("每周一、三 08:30", Fmt.Schedule(Json.O("kind", "cron", "expr", "30 8 * * 1,3")));
        Assert.Equal("每小时第 5 分", Fmt.Schedule(Json.O("kind", "cron", "expr", "5 * * * *")));
        Assert.Equal("每 30 分钟", Fmt.Schedule(Json.O("kind", "interval", "minutes", 30)));
        Assert.Equal("每 2 小时", Fmt.Schedule(Json.O("kind", "interval", "minutes", 120)));
        Assert.Equal("12月6日 08:00 一次", Fmt.Schedule(Json.O("kind", "once", "at", Ms(new DateTime(2026, 12, 6, 8, 0, 0))), Now));
        Assert.Equal("Cron 0 9 1 * *", Fmt.Schedule(Json.O("kind", "cron", "expr", "0 9 1 * *")));
    }
}

public class ScheduleTests
{
    [Fact]
    public void FormRoundTrip()
    {
        var f = new ScheduleForm { Mode = ScheduleForm.Weekly, Hour = 7, Minute = 45, Days = new SortedSet<int> { 5, 1 } };
        var j = f.ToJson();
        Assert.Equal("cron", j.Str("kind"));
        Assert.Equal("45 7 * * 1,5", j.Str("expr"));
        var back = ScheduleForm.FromJson(j);
        Assert.Equal(ScheduleForm.Weekly, back.Mode);
        Assert.Equal(new[] { 1, 5 }, back.Days.ToArray());
        Assert.Equal(ScheduleForm.Interval, ScheduleForm.FromJson(Json.O("kind", "interval", "minutes", 15)).Mode);
        Assert.Equal(0, ScheduleForm.FromCron("7 7 * * 7").Days.Single());
    }

    [Fact]
    public void Validation()
    {
        var now = new DateTime(2026, 12, 5, 12, 0, 0);
        Assert.NotNull(new ScheduleForm { Mode = ScheduleForm.Interval, IntervalMinutes = 3 }.Validate(now));
        Assert.NotNull(new ScheduleForm { Mode = ScheduleForm.Weekly, Days = new SortedSet<int>() }.Validate(now));
        Assert.NotNull(new ScheduleForm { Mode = ScheduleForm.CronMode, Expr = "61 * * * *" }.Validate(now));
        Assert.NotNull(new ScheduleForm { Mode = ScheduleForm.Once, OnceAt = now.AddMinutes(-1) }.Validate(now));
        Assert.Null(new ScheduleForm { Mode = ScheduleForm.CronMode, Expr = "*/15 9-18 * * 1-5" }.Validate(now));
    }

    [Fact]
    public void CronNext()
    {
        var from = new DateTime(2026, 12, 5, 9, 7, 30); // 周六
        var next = Cron.Parse("*/15 9-18 * * 1-5").Next(from, 3);
        Assert.Equal(new DateTime(2026, 12, 7, 9, 0, 0), next[0]); // 下周一
        Assert.Equal(new DateTime(2026, 12, 7, 9, 15, 0), next[1]);
        var daily = Cron.Parse("0 9 * * *").Next(new DateTime(2026, 12, 5, 9, 0, 0), 2);
        Assert.Equal(new DateTime(2026, 12, 6, 9, 0, 0), daily[0]);
        Assert.Equal(new DateTime(2027, 2, 28, 0, 0, 0), Cron.Parse("0 0 28 2 *").Next(new DateTime(2026, 12, 5), 1)[0]);
        Assert.Throws<FormatException>(() => Cron.Parse("* * *"));
    }
}

public class UpdateTests
{
    [Fact]
    public void Versions()
    {
        Assert.True(UpdateCheck.Newer("0.1.12", "0.1.9"));
        Assert.False(UpdateCheck.Newer("0.1.9", "0.1.9"));
        Assert.True(UpdateCheck.Newer("v0.2.0", "0.1.99"));
        Assert.Equal("limon-control-0.1.5-windows-x86_64.zip", UpdateCheck.AssetName("0.1.5"));
    }

    private static (string pub, Ed25519PrivateKeyParameters priv) Key()
    {
        var g = new Ed25519KeyPairGenerator();
        g.Init(new Ed25519KeyGenerationParameters(new SecureRandom()));
        var kp = g.GenerateKeyPair();
        return (Convert.ToBase64String(((Ed25519PublicKeyParameters)kp.Public).GetEncoded()), (Ed25519PrivateKeyParameters)kp.Private);
    }

    private static string Sign(Ed25519PrivateKeyParameters k, byte[] data)
    {
        var s = new Ed25519Signer();
        s.Init(true, k);
        s.BlockUpdate(data, 0, data.Length);
        return Convert.ToBase64String(s.GenerateSignature());
    }

    /// <summary>测试用的验签：BouncyCastle Ed25519（应用里由内核 verifyRelease 做）</summary>
    private static UpdateCheck.SumsVerifier Verifier(string pub) => (sums, sig) =>
    {
        var v = new Ed25519Signer();
        v.Init(false, new Ed25519PublicKeyParameters(Convert.FromBase64String(pub), 0));
        var data = Encoding.UTF8.GetBytes(sums);
        v.BlockUpdate(data, 0, data.Length);
        byte[] s;
        try { s = Convert.FromBase64String(sig); } catch { return null; }
        return s.Length == 64 && v.VerifySignature(s) ? UpdateCheck.ParseSums(sums) : null;
    };

    [Fact]
    public void VerifiesPackage()
    {
        var (pub, priv) = Key();
        var zip = Encoding.UTF8.GetBytes("pretend zip");
        var name = UpdateCheck.AssetName("0.1.7");
        var sums = Encoding.UTF8.GetBytes($"{UpdateCheck.Sha256Hex(zip)}  {name}\n{new string('a', 64)}  other.tar.gz\n");
        var sig = Sign(priv, sums);
        var ok = Verifier(pub);
        Assert.Null(UpdateCheck.VerifyPackage(ok, sums, sig, name, "0.1.7", zip));
        Assert.Equal("发布签名不对，拒绝升级", UpdateCheck.VerifyPackage(Verifier(Key().pub), sums, sig, name, "0.1.7", zip));
        var tampered = (byte[])sums.Clone();
        tampered[0] ^= 1;
        Assert.NotNull(UpdateCheck.VerifyPackage(ok, tampered, sig, name, "0.1.7", zip));
        Assert.NotNull(UpdateCheck.VerifyPackage(ok, sums, sig, name, "0.1.7", Encoding.UTF8.GetBytes("other")));
        Assert.NotNull(UpdateCheck.VerifyPackage(ok, sums, sig, "limon-control-0.1.6-windows-x86_64.zip", "0.1.7", zip));
        Assert.Equal(2, UpdateCheck.ParseSums(Encoding.UTF8.GetString(sums)).Count);
    }
}

public class QrTests
{
    [Fact]
    public void PicksVersionAndDrawsFinders()
    {
        Assert.Equal(1, QrCode.Encode("hi").Version);
        var q = QrCode.Encode("otpauth://totp/Limon:alice?secret=JBSWY3DPEHPK3PXPJBSWY3DPEHPK3PXP&issuer=Limon");
        Assert.Equal(q.Version * 4 + 17, q.Size);
        // 左上角定位图形：7×7 外框、内部 3×3 实心
        for (var i = 0; i < 7; i++)
        {
            Assert.True(q[i, 0]);
            Assert.True(q[0, i]);
            Assert.True(q[6, i]);
        }
        Assert.False(q[1, 1]);
        Assert.True(q[3, 3]);
        Assert.Equal(26, QrCode.DataCodewords(1) + 10);
        Assert.Throws<ArgumentException>(() => QrCode.Encode(new string('x', 500)));
    }

    /// <summary>本机有 zbarimg 时：生成图片再解码，内容必须一致</summary>
    [Fact]
    public void DecodesWithZbar()
    {
        var zbar = new[] { "/opt/homebrew/bin/zbarimg", "/usr/local/bin/zbarimg", "/usr/bin/zbarimg" }.FirstOrDefault(File.Exists);
        if (zbar == null) return;
        foreach (var text in new[] { "hi", "otpauth://totp/Limon:alice?secret=JBSWY3DPEHPK3PXP&issuer=Limon", "中文与 emoji 以外的内容 " + new string('z', 120), new string('q', 300) })
        {
            var q = QrCode.Encode(text);
            const int scale = 6, quiet = 4;
            var n = (q.Size + quiet * 2) * scale;
            var path = IOPath.Combine(IOPath.GetTempPath(), "limon-qr-" + Guid.NewGuid().ToString("N") + ".pgm");
            using (var f = File.Create(path))
            {
                var head = Encoding.ASCII.GetBytes($"P5\n{n} {n}\n255\n");
                f.Write(head, 0, head.Length);
                for (var y = 0; y < n; y++)
                for (var x = 0; x < n; x++)
                {
                    var mx = x / scale - quiet;
                    var my = y / scale - quiet;
                    var dark = mx >= 0 && my >= 0 && mx < q.Size && my < q.Size && q[mx, my];
                    f.WriteByte(dark ? (byte)0 : (byte)255);
                }
            }
            try
            {
                var psi = new ProcessStartInfo(zbar, $"--raw -q \"{path}\"") { RedirectStandardOutput = true, UseShellExecute = false, StandardOutputEncoding = Encoding.UTF8 };
                using var p = Process.Start(psi)!;
                var output = p.StandardOutput.ReadToEnd().TrimEnd('\n');
                p.WaitForExit();
                Assert.Equal(text, output);
            }
            finally { File.Delete(path); }
        }
    }
}

public class WorkerCliTests
{
    [Fact]
    public void ParsesStatus()
    {
        var json = """
        {
          "version": "0.1.3", "joined": true, "server": "h:8443#sha256-ab", "name": "办公室", "local_max_permission": "confirm",
          "service": "user", "running": true,
          "live": {"status": {"connected": false, "last_error": "连不上服务器", "server_max_permission": "readonly", "has_gui": true},
                   "mcp": [{"id": "m1", "name": "files", "enabled": true, "transport": "stdio", "state": "connected", "error": "", "tools": 4}],
                   "pending_changes": 2, "data_dir": "C:\\x"},
          "data_dir": "C:\\Users\\a\\AppData\\Local\\Limon\\worker", "has_gui": true
        }
        """;
        var s = WorkerStatus.Parse(json);
        Assert.True(s.Joined);
        Assert.Equal("user", s.Service);
        Assert.Equal("confirm", s.LocalMaxPermission);
        Assert.Equal("readonly", s.ServerMaxPermission);
        Assert.False(s.Connected);
        Assert.Equal("未连接：连不上服务器", s.Summary);
        Assert.Equal(2, s.PendingChanges);
        Assert.Equal(4, s.Mcp[0].Int("tools"));
        var idle = WorkerStatus.Parse("""{"version":"0.1.3","joined":false,"server":null,"name":null,"service":null,"running":false,"live":null,"data_dir":"d","has_gui":true}""");
        Assert.Null(idle.Service);
        Assert.Equal("还没有加入服务器", idle.Summary);
        Assert.True(idle.AutoUpdate);
    }

    [Fact]
    public void ParsesWorkerUpdate()
    {
        var s = WorkerStatus.Parse("""{"version":"0.1.7","joined":true,"auto_update":false,"install_kind":"windows_app","service":"user","running":true,"data_dir":"d","has_gui":true,"live":{"status":{"connected":true,"running_tools":1},"idle_secs":null,"update":{"state":"ready","latest":"0.1.8","error":"","kind":"windows_app"}}}""");
        Assert.False(s.AutoUpdate);
        Assert.Equal("windows_app", s.InstallKind);
        Assert.Null(s.IdleSecs);
        Assert.True(s.HasNewVersion);
        Assert.False(s.UpdateBusy);
        Assert.Equal("0.1.8", s.Latest);
    }

    [Fact]
    public void BuildsMcpAddArgs()
    {
        var stdio = Json.O("name", "files", "transport", "stdio", "command", "npx", "args", Json.A("-y", "@mcp/fs", "C:\\My Docs"), "env", Json.A(Json.O("key", "A", "value", "1=2")), "cwd", "", "trusted", true);
        Assert.Equal(new[] { "mcp", "add", "files", "--trusted", "--env", "A=1=2", "--", "npx", "-y", "@mcp/fs", "C:\\My Docs" }, WorkerCli.AddArgs(stdio));
        var http = Json.O("name", "web", "transport", "http", "url", "https://x/mcp", "headers", Json.A(Json.O("key", "Authorization", "value", "Bearer t")));
        Assert.Equal(new[] { "mcp", "add", "web", "--url", "https://x/mcp", "--header", "Authorization=Bearer t" }, WorkerCli.AddArgs(http));
    }

    [Fact]
    public void BuildsMcpEditArgs()
    {
        var http = Json.O("name", "web2", "transport", "http", "url", "https://x/mcp", "trusted", false, "headers", new JArr());
        Assert.Equal(new[] { "mcp", "edit", "id1", "--rename", "web2", "--trusted", "false", "--url", "https://x/mcp" }, WorkerCli.EditArgs("id1", http));
        var stdio = Json.O("name", "fs", "transport", "stdio", "command", "npx", "args", Json.A("-y"), "cwd", "C:\\w", "trusted", true);
        Assert.Equal(new[] { "mcp", "edit", "id2", "--rename", "fs", "--trusted", "true", "--cwd", "C:\\w", "--", "npx", "-y" }, WorkerCli.EditArgs("id2", stdio));
    }

    [Fact]
    public void QuotesArguments()
    {
        Assert.Equal("abc", Proc.Quote("abc"));
        Assert.Equal("\"a b\"", Proc.Quote("a b"));
        Assert.Equal("\"\"", Proc.Quote(""));
        Assert.Equal("\"a\\\"b\"", Proc.Quote("a\"b"));
        Assert.Equal("\"C:\\My Docs\\\\\"", Proc.Quote("C:\\My Docs\\"));
    }
}

public class ServerTextTests
{
    [Fact]
    public void ParsesStatusJson()
    {
        var json = """
        {"version":"0.1.5","service":{"installed":true,"name":"LimonServer","state":"running","pid":4321,"autostart":true,"exe":"C:\\Program Files\\Limon\\Server\\limon-server.exe"},
         "data_dir":"C:\\ProgramData\\Limon\\server","run_info_readable":false,"admins":null,
         "address":"192.168.1.5:8443#sha256-0123abcd","setup_url":null,"started_at":1796467755000,"running_version":"0.1.5"}
        """;
        var st = ServerText.Status.Parse(json);
        Assert.True(st.Installed);
        Assert.True(st.Running);
        Assert.True(st.Autostart);
        Assert.False(st.InfoReadable);
        Assert.Equal("192.168.1.5:8443#sha256-0123abcd", st.Address);
        Assert.Equal("", st.SetupUrl);
        var none = ServerText.Status.Parse("""{"service":{"installed":false,"state":null},"address":"localhost:8443#sha256-ab","setup_url":"https://localhost:8443/setup#t"}""");
        Assert.False(none.Installed);
        Assert.False(none.Running);
        Assert.Equal("https://localhost:8443/setup#t", none.SetupUrl);
        Assert.Equal("https://192.168.1.5:8443/", ServerText.AdminUrl(st.Address));
    }

    [Fact]
    public void Args()
    {
        Assert.Equal(new[] { "run", "--stop-on-stdin-close", "--data-dir", "D", "--port", "9443", "--public-host", "a.b" }, ServerText.RunArgs("D", 9443, " a.b "));
        Assert.Equal(new[] { "install-service", "--port", "8443" }, ServerText.InstallArgs(8443, ""));
        Assert.Equal("INFO 启动", ServerText.StripAnsi("\u001b[32mINFO\u001b[0m 启动"));
    }
}

/// <summary>内置浏览器（docs/browser.md）的纯逻辑：地址检查、站点名、地址栏、命令映射、截图换算、标签列表</summary>
public class BrowserTextTests
{
    [Fact]
    public void AllowsOnlyHttpAndBlank()
    {
        Assert.True(BrowserText.Allowed("https://example.com/a?b=1"));
        Assert.True(BrowserText.Allowed("http://192.168.1.1"));
        Assert.True(BrowserText.Allowed("about:blank"));
        foreach (var u in new[] { "file:///C:/x", "javascript:alert(1)", "intent://x", "mailto:a@b.c", "about:config", "data:text/html,x", "" })
            Assert.False(BrowserText.Allowed(u), u);
    }

    [Fact]
    public void SiteStripsWww()
    {
        Assert.Equal("example.com", BrowserText.Site("https://WWW.Example.com/path"));
        Assert.Equal("mail.example.com", BrowserText.Site("https://mail.example.com"));
        Assert.Equal("192.168.1.1", BrowserText.Site("http://192.168.1.1:8080/"));
        Assert.Equal("", BrowserText.Site("about:blank"));
    }

    [Fact]
    public void AddressBarInput()
    {
        Assert.Equal("https://example.com", BrowserText.FromAddressBar(" example.com "));
        Assert.Equal("https://example.com/a b", BrowserText.FromAddressBar("https://example.com/a b") is { } x ? x.Replace("%20", " ") : null);
        Assert.Equal("http://localhost:3000/x", BrowserText.FromAddressBar("localhost:3000/x"));
        Assert.Equal("http://192.168.1.1", BrowserText.FromAddressBar("192.168.1.1"));
        Assert.Null(BrowserText.FromAddressBar("hello world"));
        Assert.Null(BrowserText.FromAddressBar("javascript:alert(1)"));
        Assert.Null(BrowserText.FromAddressBar("file:///c:/a"));
        Assert.Null(BrowserText.FromAddressBar("intranet"));
    }

    [Fact]
    public void CommandMapping()
    {
        Assert.Equal("text", BrowserText.Command("get_text"));
        Assert.Equal("fill", BrowserText.Command("fill_form"));
        Assert.Equal("press", BrowserText.Command("press_key"));
        Assert.Equal("click", BrowserText.Command("click"));
        Assert.Null(BrowserText.Command("navigate"));
        Assert.True(BrowserText.AppendsSnapshot("scroll"));
        Assert.False(BrowserText.AppendsSnapshot("snapshot"));
    }

    [Fact]
    public void ShotScaling()
    {
        Assert.Equal((1280, 720), BrowserText.ShotSize(2560, 1440));
        Assert.Equal((800, 600), BrowserText.ShotSize(800, 600));
        Assert.Equal((640, 1280), BrowserText.ShotSize(1000, 2000));
        // 视口 1280×720 CSS、dpr 2：截图原始 2560 宽，缩到 1280，图上 1 像素 = 1 CSS 像素
        var m = BrowserText.DefaultMap(1280, 720, 2);
        Assert.Equal((100.0, 50.0), m.ToCss(100, 50));
        // 元素截图：偏移 + 缩放
        var e = new BrowserText.ShotMap(0.5, 10, 20);
        Assert.Equal((60.0, 70.0), e.ToCss(100, 100));
    }

    [Fact]
    public void TabListFormat()
    {
        var s = BrowserText.TabList(new List<(string, string)> { ("首页", "https://a.com/"), ("", "about:blank") }, 1);
        Assert.Equal("[1] 首页 — https://a.com/\n[2] （无标题） — about:blank（当前）", s);
        Assert.True(BrowserText.ValidId("01JD-abc_9"));
        Assert.False(BrowserText.ValidId("../x"));
    }
}
