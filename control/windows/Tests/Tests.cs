using System.Diagnostics;
using System.Text;
using Limon;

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
    public void BadJsonThrows() => Assert.ThrowsAny<FormatException>(() => Json.Parse("{\"a\":"));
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
