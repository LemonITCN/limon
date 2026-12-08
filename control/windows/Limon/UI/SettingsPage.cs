using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Shapes;

namespace Limon;

/// <summary>设置（docs/ui.md 3.9）：账号、安全、MCP 插件、通知、外观、关于、退出登录。</summary>
internal sealed class SettingsPage : Page
{
    private readonly StackPanel col = new();

    public override string NavKey => "settings";
    public override UIElement? Title => K.Text("设置", 15, bold: true);

    /// <summary>栏目：0 通用、1 智能体、2 Skills、3 记忆、4 指令（docs/ui.md 6.3）</summary>
    private int tab;
    private static readonly string[] Tabs = { "通用", "智能体", "Skills", "记忆", "指令" };

    public SettingsPage(int tab = 0) { this.tab = tab; }

    public override UIElement? Actions => K.Segmented(Tabs, tab, i => W.Navigate(new SettingsPage(i)));

    public override FrameworkElement Build()
    {
        switch (tab)
        {
            case 1: return K.Page(PersonalPages.Agents(W));
            case 2: return K.Page(PersonalPages.Skills(W));
            case 3: return K.Page(PersonalPages.Memories(W));
            case 4: return K.Page(PersonalPages.Instructions(W));
        }
        Render();
        Ui.Run(async () =>
        {
            try
            {
                await S.LoadMe();
                Render();
            }
            catch (ApiException) { }
        });
        return K.Page(col);
    }

    private void Render()
    {
        col.Children.Clear();
        var s = S;
        var u = s.User;
        var sec = s.Security;

        // 账号
        col.Children.Add(K.Section("账号",
            K.SettingRow("显示名", K.Row(4, K.Text(u.Str("display_name"), 13.5, Th.Text2), K.IconBtn("pencil", "修改", () => EditProfile("display_name", "显示名"), 14))),
            K.SettingRow("用户名", K.Text(u.Str("username"), 13.5, Th.Text2)),
            K.SettingRow("邮箱", K.Row(4, K.Text(u.Str("email") is { Length: > 0 } e ? e : "未填写", 13.5, Th.Text2), K.IconBtn("pencil", "修改", () => EditProfile("email", "邮箱"), 14))),
            K.SettingRow("密码", K.Btn("修改密码", ChangePassword))));

        // 安全
        var totp = sec.Bool("totp_enabled");
        var mode = sec.Str("twofa_mode", "off");
        var modes = new[] { "off", "login", "launch" };
        var modeCtl = K.Segmented(new[] { "关闭", "登录时", "每次进入 App" }, Math.Max(0, Array.IndexOf(modes, mode)), i => Ui.Run(() => PutSecurity(Json.O("twofa_mode", modes[i]))));
        modeCtl.IsEnabled = totp;
        var bioOn = sec.Str("launch_method") == "biometric" && Settings.Shared.BioKeyId(s.TokenId).Length > 0;
        var methodCtl = K.Segmented(new[] { "验证码", "Windows Hello" }, bioOn ? 1 : 0, i => Ui.Run(() => SetLaunchMethod(i == 1)));
        methodCtl.IsEnabled = totp && mode == "launch";
        var lockOpts = new[] { 60, 300, 900, 3600 };
        var lockCtl = K.Segmented(new[] { "1 分钟", "5 分钟", "15 分钟", "60 分钟" }, Math.Max(0, Array.IndexOf(lockOpts, (int)sec.Long("lock_after_s", 300))), i => Ui.Run(() => PutSecurity(Json.O("lock_after_s", lockOpts[i]))));
        lockCtl.IsEnabled = totp && mode == "launch";
        var devices = new StackPanel();
        col.Children.Add(K.Margin(K.Section("安全",
            K.SettingRow("两步验证", totp
                ? K.Row(8, K.Chip("已启用", Th.B(0x265AD94Cu), Th.Success), K.Btn("关闭", DisableTotp, "danger"))
                : K.Btn("启用", () => Ui.Run(EnableTotp), "primary")),
            K.SettingRow("验证时机", modeCtl, "「每次进入 App」：每次打开 Limon、或离开超过设定时间后，都要输验证码解锁"),
            K.SettingRow("进入 App 的验证方式", methodCtl, "Windows Hello：用这台电脑的 PIN、指纹或人脸解锁（密钥保存在本机安全硬件里）；不可用时用验证码"),
            K.SettingRow("离开多久后要重新验证", lockCtl),
            K.Margin(devices, 0, 0, 0, 0)), 0, 22, 0, 0));
        Ui.Run(() => LoadDevices(devices));

        // MCP 插件
        var serverMcp = new StackPanel();
        var myMcp = new StackPanel();
        var addMine = K.Btn("添加", () => EditMine(null), "secondary", "plus");
        col.Children.Add(K.Margin(K.Text("MCP 插件", 13, Th.Text2, bold: true), 4, 22, 0, 8));
        col.Children.Add(K.Margin(K.Muted("服务器提供", 12), 4, 0, 0, 6));
        col.Children.Add(serverMcp);
        col.Children.Add(K.Margin(K.Bar(null, K.Row(6, K.Muted("我的", 12), K.Info("只能添加 HTTP 方式的 MCP；服务器不允许连内网地址")), addMine), 4, 14, 0, 6));
        col.Children.Add(myMcp);
        Ui.Run(() => LoadMcp(serverMcp, myMcp));

        // 通知
        var email = new StackPanel();
        col.Children.Add(K.Margin(K.Section("通知",
            K.SettingRow("系统通知", K.Switch(Settings.Shared.SystemNotifications, on => Settings.Shared.SystemNotifications = on)),
            email), 0, 22, 0, 0));
        Ui.Run(() => LoadEmailPrefs(email, u.Str("email").Length > 0));

        // 内置浏览器（docs/browser.md）
        var sites = new StackPanel();
        col.Children.Add(K.Margin(K.Section("内置浏览器",
            K.SettingRow("内置浏览器", K.Switch(Settings.Shared.BrowserEnabled, on =>
            {
                Settings.Shared.BrowserEnabled = on;
                S.ReportBrowser();
            }), "打开后，AI 可以在这台电脑的内置浏览器里打开网页、点击和填写；每个网站第一次访问要你允许，密码和验证码只由你自己输入"),
            K.SettingRow("允许 AI 获取位置", K.Switch(Settings.Shared.LocationEnabled, on =>
            {
                Settings.Shared.LocationEnabled = on;
                S.ReportLocation();
            })),
            K.SettingRow("清除内置浏览器数据", K.Btn("清除", () => Ui.Run(ClearBrowserData), "danger"), "清除内置浏览器的 Cookie、缓存和网站登录状态"),
            sites), 0, 22, 0, 0));
        RenderSites(sites);

        // 已保存的网站密码（worker 内置浏览器「填写登录信息」时保存，docs/worker-browser.md 3.5）
        var creds = new StackPanel();
        col.Children.Add(K.Margin(K.Section("已保存的网站密码", creds), 0, 22, 0, 0));
        Ui.Run(() => LoadCredentials(creds));

        // 外观
        var appearances = new[] { "system", "light", "dark" };
        col.Children.Add(K.Margin(K.Section("外观",
            K.SettingRow("主题", K.Segmented(new[] { "跟随系统", "浅色", "深色" }, Math.Max(0, Array.IndexOf(appearances, Settings.Shared.Appearance)), i =>
            {
                Settings.Shared.Appearance = appearances[i];
                Th.Apply(appearances[i]);
            })),
            K.SettingRow("发送消息", K.Segmented(new[] { "Enter", "Ctrl+Enter" }, Settings.Shared.SendKey == "ctrl_enter" ? 1 : 0, i => Settings.Shared.SendKey = i == 1 ? "ctrl_enter" : "enter"),
                "选 Enter 时 Shift+Enter 换行；选 Ctrl+Enter 时 Enter 换行")), 0, 22, 0, 0));

        // 关于
        var serverVersion = K.Text("", 13.5, Th.Text2);
        var updateRow = new ContentControl { Content = K.Btn("检查更新", () => W.Updater?.CheckNow(true)) };
        // 头一行：柠檬宝宝 + 名字 + 版本号
        var brand = K.Bar(Mascot.Image(52), K.Col(2, K.Text("Limon", 15, bold: true), K.Text("版本 " + AppInfo.Version, 12.5, Th.Text2)), null, 14);
        brand.Margin = new Thickness(14, 12, 14, 12);
        col.Children.Add(K.Margin(K.Section("关于",
            brand,
            ServerRow(s.Api.Server),
            K.SettingRow("服务器版本", serverVersion),
            K.SettingRow("检查更新", updateRow),
            K.SettingRow("开源许可", K.Link("查看", () => Ui.OpenUrl("https://github.com/LemonITCN/limon/blob/main/LICENSE")))), 0, 22, 0, 0));
        Ui.Run(async () =>
        {
            try { serverVersion.Text = (await s.Api.Get("/api/info")).Str("version"); }
            catch (ApiException) { }
        });

        var logout = K.Btn("退出登录", () =>
        {
            if (Dialog.Confirm("退出登录", "退出后需要重新输入密码登录。", "退出登录", danger: true)) Ui.Run(() => W.Logout(S.Api));
        }, "danger", "logout");
        logout.HorizontalAlignment = HorizontalAlignment.Left;
        col.Children.Add(K.Margin(logout, 0, 22, 0, 0));
    }

    /// <summary>「已允许的网站」：只列「一直允许」的，可逐个删除</summary>
    private void RenderSites(StackPanel box)
    {
        box.Children.Clear();
        var list = Settings.Shared.BrowserSites;
        if (list.Count == 0)
        {
            box.Children.Add(K.SettingRow("已允许的网站", K.Text("无", 13.5, Th.Text2)));
            return;
        }
        box.Children.Add(K.Margin(K.Muted("已允许的网站", 12), 14, 10, 14, 4));
        foreach (var site in list.OrderBy(x => x, StringComparer.Ordinal))
        {
            var row = K.Bar(K.Text(site, 13.5), null, K.IconBtn("trash", "删除", () =>
            {
                Settings.Shared.RemoveSite(site);
                RenderSites(box);
            }, 15), 8);
            row.Margin = new Thickness(14, 2, 8, 2);
            box.Children.Add(row);
        }
    }

    /// <summary>已保存的网站密码：网站、用户名、上次使用时间，可逐个删除（不返回密码）</summary>
    private async Task LoadCredentials(StackPanel host)
    {
        try
        {
            var list = (await S.Api.GetList("/api/me/credentials")).Objs().ToList();
            host.Children.Clear();
            if (list.Count == 0)
            {
                host.Children.Add(K.Margin(K.Muted("没有保存的密码", 13), 14, 12, 14, 12));
                return;
            }
            foreach (var c in list)
            {
                var id = c.Str("id");
                var origin = c.Str("origin");
                var username = c.Str("username");
                var used = c.Long("last_used_at");
                var info = K.Col(2, K.Text(origin, 13.5),
                    K.Muted(used > 0 ? $"{username} · 上次使用 {Fmt.Time(used)}" : $"{username} · 未使用过", 12));
                var del = K.IconBtn("trash", "删除", () => Ui.Run(async () =>
                {
                    if (!Dialog.Confirm("删除保存的密码", $"删除 {origin} 的账号「{username}」？", "删除", danger: true)) return;
                    try
                    {
                        await S.Api.Delete($"/api/me/credentials/{Uri.EscapeDataString(id)}");
                        await LoadCredentials(host);
                    }
                    catch (ApiException e) { W.ShowToast(e.Message); }
                }), 15);
                var row = K.Bar(K.Icon("key", 16, Th.Text2), info, del, 10);
                row.Margin = new Thickness(14, 6, 8, 6);
                host.Children.Add(row);
            }
        }
        catch (ApiException e)
        {
            host.Children.Clear();
            host.Children.Add(K.Margin(K.Muted(e.Message, 12), 14, 8, 14, 8));
        }
    }

    private async Task ClearBrowserData()
    {
        if (!Dialog.Confirm("清除内置浏览器数据", "会清除内置浏览器里的 Cookie、缓存和所有网站的登录状态，网站需要重新登录。", "清除", danger: true)) return;
        try
        {
            if (W.Browser != null && BrowserPanel.EnvStarted) await W.Browser.ClearData();
            else BrowserPanel.ClearProfileFolder();
            W.ShowToast("已清除");
        }
        catch (Exception e) { W.ShowToast("清除失败：" + e.Message); }
    }

    /// <summary>「服务器」行：标题固定在左边，地址占剩下的宽度，放不下时末尾用省略号截断（悬停看全），复制按钮在最右</summary>
    private FrameworkElement ServerRow(string server)
    {
        var addr = K.Text(server, 12.5, Th.Text2);
        addr.TextTrimming = TextTrimming.CharacterEllipsis;
        addr.TextWrapping = TextWrapping.NoWrap;
        addr.HorizontalAlignment = HorizontalAlignment.Right;
        addr.VerticalAlignment = VerticalAlignment.Center;
        addr.Margin = new Thickness(12, 0, 4, 0);
        addr.ToolTip = server;
        var g = new Grid { Margin = new Thickness(14, 10, 14, 10), MinHeight = 36 };
        g.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        g.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        var label = K.Text("服务器");
        label.VerticalAlignment = VerticalAlignment.Center;
        g.Children.Add(label);
        Grid.SetColumn(addr, 1);
        g.Children.Add(addr);
        var copy = K.IconBtn("copy", "复制", () => W.ShowToast(Ui.CopyText(server) ? "已复制" : "复制失败"), 14);
        Grid.SetColumn(copy, 2);
        g.Children.Add(copy);
        return g;
    }

    private void EditProfile(string field, string label)
    {
        var s = S;
        var v = Dialog.Prompt("修改" + label, "", s.User.Str(field), "保存", async v =>
        {
            try
            {
                await s.Api.Patch("/api/me", Json.O(field, v));
                await s.LoadMe();
                return null;
            }
            catch (ApiException e) { return e.Message; }
        });
        if (v != null) Render();
    }

    private void ChangePassword()
    {
        var oldp = new PasswordBox();
        var newp = new PasswordBox();
        var again = new PasswordBox();
        var d = new Dialog("修改密码", K.Col(12, K.Field("当前密码", oldp), K.Field("新密码（至少 10 位）", newp), K.Field("再输一次新密码", again)));
        d.AddButton("取消", "secondary");
        d.AddButton("修改", "primary", async () =>
        {
            if (newp.Password.Length < 10) throw new Exception("新密码至少 10 位");
            if (newp.Password != again.Password) throw new Exception("两次输入的新密码不一样");
            try { await S.Api.Post("/api/me/password", Json.O("old_password", oldp.Password, "new_password", newp.Password)); }
            catch (ApiException e) { throw new Exception(e.Message); }
            return true;
        }, true);
        d.Loaded += (_, _) => oldp.Focus();
        d.ShowDialog();
        // 改密码会注销本用户全部令牌（docs/security.md 2.3），回登录页
        Ui.Run(async () =>
        {
            try { await S.Api.Get("/api/me"); }
            catch (ApiException) { }
        });
    }

    /// <summary>进入 App 的验证方式：开 Windows Hello 时新建本机密钥并登记公钥</summary>
    private async Task SetLaunchMethod(bool hello)
    {
        var s = S;
        if (!hello)
        {
            await PutSecurity(Json.O("launch_method", "totp"));
            return;
        }
        if (!await Hello.Supported())
        {
            Dialog.Info("Windows Hello 不可用", "这台电脑没有设置 Windows Hello（PIN、指纹或人脸），请先在 Windows 设置 → 账户 → 登录选项里设置。");
            Render();
            return;
        }
        if (s.TokenId.Length == 0) await s.LoadMe();
        try
        {
            W.Activate();
            var pub = await Hello.Create(s.TokenId);
            var r = await s.Api.Post("/api/me/biometric-keys", Json.O("public_key", Convert.ToBase64String(pub), "label", "Windows Hello · " + Environment.MachineName));
            Settings.Shared.SetBioKeyId(s.TokenId, r.Str("key_id"));
            await PutSecurity(Json.O("launch_method", "biometric"));
            W.ShowToast("已开启 Windows Hello 解锁");
        }
        catch (ApiException e)
        {
            Dialog.Info("开启失败", e.Message);
            Render();
        }
        catch (Exception e)
        {
            Dialog.Info("开启失败", e.Message);
            Render();
        }
    }

    private async Task PutSecurity(JObj patch)
    {
        var sec = S.Security;
        var body = Json.O("twofa_mode", sec.Str("twofa_mode", "off"), "launch_method", sec.Str("launch_method", "totp"), "lock_after_s", sec.Long("lock_after_s", 300));
        foreach (var kv in patch) body[kv.Key] = kv.Value;
        try
        {
            await S.Api.Put("/api/me/security", body);
            await S.LoadMe();
        }
        catch (ApiException e) { W.ShowToast(e.Message); }
        Render();
    }

    /// <summary>启用两步验证：二维码与密钥 → 输验证码 → 显示 10 个恢复码并要求「我已保存」</summary>
    private async Task EnableTotp()
    {
        JObj setup;
        try { setup = await S.Api.Post("/api/me/totp/setup"); }
        catch (ApiException e)
        {
            W.ShowToast(e.Message);
            return;
        }
        var secret = setup.Str("secret");
        var code = K.Input();
        code.MaxLength = 6;
        code.FontSize = 18;
        var qr = QrImage(setup.Str("otpauth_url"), 180);
        var content = K.Col(12,
            K.Text("用验证器 App（Google Authenticator、Microsoft Authenticator 等）扫描二维码，或手动输入密钥。", 13, Th.Text2, wrap: true),
            qr,
            K.Bar(null, K.Selectable(secret, 13, mono: true), K.IconBtn("copy", "复制密钥", () => W.ShowToast(Ui.CopyText(secret) ? "已复制" : "复制失败"), 14)),
            K.Field("验证器上显示的 6 位验证码", code));
        var d = new Dialog("启用两步验证", content, 420);
        JArr? codes = null;
        d.AddButton("取消", "secondary");
        d.AddButton("启用", "primary", async () =>
        {
            try { codes = (await S.Api.Post("/api/me/totp/enable", Json.O("code", code.Text.Trim()))).ArrOrEmpty("recovery_codes"); }
            catch (ApiException e) { throw new Exception(e.Message); }
            return true;
        }, true);
        d.Loaded += (_, _) => code.Focus();
        d.ShowDialog();
        if (codes == null) return;
        ShowRecoveryCodes(codes.Strs());
        try { await S.LoadMe(); } catch (ApiException) { }
        Render();
    }

    private void ShowRecoveryCodes(List<string> codes)
    {
        var text = string.Join("\n", codes);
        var grid = new UniformGrid2(2);
        foreach (var c in codes) grid.Add(K.Text(c, 14, Th.Text, bold: false));
        foreach (TextBlock t in grid.Items) t.FontFamily = Th.MonoFont;
        var content = K.Col(12,
            K.Text("每个恢复码只能用一次，手机丢了时用它登录。请抄下来或存到安全的地方，关闭后不能再查看。", 13, Th.Text2, wrap: true),
            K.Card(grid.Panel, 14),
            K.Btn("复制全部", () => W.ShowToast(Ui.CopyText(text) ? "已复制" : "复制失败"), "secondary", "copy"));
        var d = new Dialog("恢复码", content, 420);
        d.AddButton("我已保存", "primary", () => Task.FromResult(true), true);
        d.ShowDialog();
    }

    private void DisableTotp()
    {
        var pass = new PasswordBox();
        var code = K.Input();
        var d = new Dialog("关闭两步验证", K.Col(12, K.Text("关闭后登录只需要密码。", 13, Th.Text2), K.Field("密码", pass), K.Field("验证码或恢复码", code)));
        var done = false;
        d.AddButton("取消", "secondary");
        d.AddButton("关闭两步验证", "dangerFill", async () =>
        {
            try { await S.Api.Post("/api/me/totp/disable", Json.O("password", pass.Password, "code", code.Text.Trim())); }
            catch (ApiException e) { throw new Exception(e.Message); }
            done = true;
            return true;
        }, true);
        d.ShowDialog();
        if (!done) return;
        Ui.Run(async () =>
        {
            try { await S.LoadMe(); } catch (ApiException) { }
            Render();
        });
    }

    private async Task LoadDevices(StackPanel host)
    {
        try
        {
            var list = (await S.Api.GetList("/api/me/tokens")).Objs().ToList();
            host.Children.Clear();
            host.Children.Add(K.Margin(K.Text("登录的设备", 14), 14, 10, 14, 4));
            foreach (var t in list)
            {
                var id = t.Str("id");
                var cur = t.Bool("current");
                var info = K.Col(2, K.Row(6, K.Text(t.Str("device_name") is { Length: > 0 } dn ? dn : "未知设备", 13.5), cur ? K.Chip("本机") : null),
                    K.Muted($"{t.Str("platform")} · {t.Str("last_ip")} · 最近使用 {Fmt.Time(t.Long("last_seen"))}", 12));
                var btn = cur ? null : K.Btn("注销", () => Ui.Run(async () =>
                {
                    if (!Dialog.Confirm("注销设备", $"注销「{t.Str("device_name")}」？那台设备需要重新登录。", "注销", danger: true)) return;
                    try
                    {
                        await S.Api.Delete($"/api/me/tokens/{id}");
                        await LoadDevices(host);
                    }
                    catch (ApiException e) { W.ShowToast(e.Message); }
                }), "danger");
                var row = K.Bar(K.Icon(t.Str("platform").StartsWith("windows", StringComparison.Ordinal) ? "windows" : "laptop", 16, Th.Text2), info, btn, 10);
                row.Margin = new Thickness(14, 6, 14, 6);
                host.Children.Add(row);
            }
        }
        catch (ApiException e)
        {
            host.Children.Clear();
            host.Children.Add(K.Margin(K.Muted(e.Message, 12), 14, 8, 14, 8));
        }
    }

    private async Task LoadMcp(StackPanel server, StackPanel mine)
    {
        try
        {
            var list = (await S.Api.GetList("/api/mcp")).Objs().ToList();
            McpViews.RenderList(server, list.Where(m => m.Str("scope") == "global").ToList(), false, null, null, null);
            McpViews.RenderList(mine, list.Where(m => m.Str("scope") == "user").ToList(), true, EditMine, m => Ui.Run(async () =>
            {
                if (!Dialog.Confirm("删除 MCP", $"删除「{m.Str("name")}」？", "删除", danger: true)) return;
                try
                {
                    await S.Api.Delete($"/api/mcp/{m.Str("id")}");
                    await LoadMcp(server, mine);
                }
                catch (ApiException e) { W.ShowToast(e.Message); }
            }), (m, on) => Ui.Run(async () =>
            {
                var body = McpViews.InputOf(m);
                body["enabled"] = on;
                try { await S.Api.Put($"/api/mcp/{m.Str("id")}", body); }
                catch (ApiException e) { W.ShowToast(e.Message); }
                await LoadMcp(server, mine);
            }));
            serverMcpHost = server;
            mineHost = mine;
        }
        catch (ApiException e)
        {
            server.Children.Clear();
            server.Children.Add(K.ErrorBar(e.Message));
        }
    }

    private StackPanel? serverMcpHost, mineHost;

    private void EditMine(JObj? m)
    {
        if (McpViews.Edit(m, httpOnly: true, allowTrusted: false, async body =>
            {
                if (m == null) await S.Api.Post("/api/mcp", body);
                else await S.Api.Put($"/api/mcp/{m.Str("id")}", body);
            }) && serverMcpHost != null && mineHost != null) Ui.Run(() => LoadMcp(serverMcpHost, mineHost));
    }

    private async Task LoadEmailPrefs(StackPanel host, bool hasEmail)
    {
        host.Children.Clear();
        if (!hasEmail)
        {
            host.Children.Add(K.SettingRow("邮件通知", K.Muted("没有填写邮箱，请先在「账号」里填写，或联系管理员", 12.5)));
            return;
        }
        try
        {
            var prefs = (await S.Api.Get("/api/me/notify-prefs")).ObjOrEmpty("email");
            var kinds = new[] { ("task_done", "定时任务完成"), ("task_failed", "定时任务失败"), ("confirm", "需要确认"), ("session_error", "会话出错") };
            host.Children.Add(K.Margin(K.Text("邮件通知", 14), 14, 10, 14, 2));
            foreach (var (k, label) in kinds)
            {
                var key = k;
                host.Children.Add(K.SettingRow(label, K.Switch(prefs.Bool(k), on => Ui.Run(async () =>
                {
                    prefs[key] = on;
                    try { await S.Api.Put("/api/me/notify-prefs", Json.O("email", prefs)); }
                    catch (ApiException e) { W.ShowToast(e.Message); }
                }))));
            }
        }
        catch (ApiException e) { host.Children.Add(K.Margin(K.Muted(e.Message, 12), 14, 8, 14, 8)); }
    }

    /// <summary>二维码图片（白底黑块，四周留 4 格空白）</summary>
    public static FrameworkElement QrImage(string text, double size)
    {
        QrCode qr;
        try { qr = QrCode.Encode(text); }
        catch (Exception e) { return K.Muted(e.Message, 12); }
        var n = qr.Size + 8;
        var g = new GeometryGroup { FillRule = FillRule.Nonzero };
        for (var y = 0; y < qr.Size; y++)
        for (var x = 0; x < qr.Size; x++)
            if (qr[x, y]) g.Children.Add(new RectangleGeometry(new Rect(x + 4, y + 4, 1, 1)));
        var dg = new DrawingGroup();
        dg.Children.Add(new GeometryDrawing(Brushes.White, null, new RectangleGeometry(new Rect(0, 0, n, n))));
        dg.Children.Add(new GeometryDrawing(Brushes.Black, null, g));
        var img = new Image { Source = new DrawingImage(dg), Width = size, Height = size, HorizontalAlignment = HorizontalAlignment.Center };
        RenderOptions.SetEdgeMode(img, EdgeMode.Aliased);
        return img;
    }

    /// <summary>两列排列（恢复码）</summary>
    private sealed class UniformGrid2
    {
        public readonly System.Windows.Controls.Primitives.UniformGrid Panel;
        public readonly List<UIElement> Items = new();

        public UniformGrid2(int cols) { Panel = new System.Windows.Controls.Primitives.UniformGrid { Columns = cols }; }

        public void Add(FrameworkElement e)
        {
            e.Margin = new Thickness(0, 3, 0, 3);
            Items.Add(e);
            Panel.Children.Add(e);
        }
    }
}
