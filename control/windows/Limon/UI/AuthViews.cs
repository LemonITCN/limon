using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;

namespace Limon;

/// <summary>登录前后的整页视图：登录（含验证码 / 恢复码）、强制改密码、解锁（docs/ui.md 3.1、3.2）。</summary>
internal static class AuthViews
{
    /// <summary>居中卡片：Limon 图标 + 标题 + 内容</summary>
    private static FrameworkElement Shell(string title, UIElement content, string? subtitle = null)
    {
        var logo = new Image { Source = AppIcon.Image, Width = 56, Height = 56, HorizontalAlignment = HorizontalAlignment.Center };
        var head = K.Col(6, logo, Center(K.Title(title, 20)), subtitle == null ? null : Center(K.Muted(subtitle, 13)));
        var col = K.Col(22, head, content);
        col.Width = 360;
        var bg = new Grid { Background = Th.Bg };
        bg.Children.Add(new ScrollViewer
        {
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto, Focusable = false,
            Content = new Border { Child = col, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(24, 40, 24, 40) },
        });
        return bg;
    }

    private static T Center<T>(T e) where T : FrameworkElement
    {
        e.HorizontalAlignment = HorizontalAlignment.Center;
        return e;
    }

    private static Button Wide(Button b)
    {
        b.HorizontalAlignment = HorizontalAlignment.Stretch;
        b.Padding = new Thickness(14, 9, 14, 9);
        return b;
    }

    /// <summary>
    /// 登录页。成功后回调 (api, token, user JObj, mustChangePassword)。
    /// </summary>
    public static FrameworkElement Login(string? presetServer, string? message, Action<Api, string, JObj, bool> done)
    {
        var settings = Settings.Shared;
        var history = settings.ServerHistory;
        var server = K.Input(presetServer ?? history.FirstOrDefault() ?? "");
        var user = K.Input(settings.LastUsername);
        var pass = new PasswordBox();
        var err = new ContentControl();
        var host = new ContentControl();
        Api? api = null;
        string ticket = "";

        void ShowError(string? m) => err.Content = string.IsNullOrEmpty(m) ? null : K.ErrorBar(m!);

        UIElement serverField = K.WithPlaceholder(server, "host:8443#sha256-…");
        if (history.Count > 0)
        {
            var pick = K.IconBtn("clock", "最近使用的服务器", null, 16);
            pick.Click += (_, _) =>
            {
                var m = new ContextMenu();
                foreach (var h in history) m.Items.Add(K.Item(h, () => server.Text = h));
                m.PlacementTarget = pick;
                m.IsOpen = true;
            };
            serverField = K.Bar(null, serverField, pick, 4);
        }

        Button? loginBtn = null;
        async Task DoLogin()
        {
            ShowError(null);
            string addr;
            try { addr = Api.Normalize(server.Text); }
            catch (ApiException e)
            {
                ShowError(e.Message);
                return;
            }
            if (user.Text.Trim().Length == 0 || pass.Password.Length == 0)
            {
                ShowError("请填写用户名和密码");
                return;
            }
            loginBtn!.IsEnabled = false;
            try
            {
                api?.Dispose();
                api = new Api(addr);
                var r = await api.Post("/api/auth/login", Json.O("username", user.Text.Trim(), "password", pass.Password, "device_name", Environment.MachineName, "platform", "windows"));
                settings.RememberServer(addr);
                settings.LastUsername = user.Text.Trim();
                if (r.Bool("need_totp"))
                {
                    ticket = r.Str("ticket");
                    host.Content = TotpStep();
                    return;
                }
                Finish(r);
            }
            catch (ApiException e) { ShowError(e.Message); }
            finally { loginBtn!.IsEnabled = true; }
        }

        void Finish(JObj r)
        {
            var token = r.Str("token");
            api!.SetToken(token);
            var a = api;
            api = null;
            done(a, token, r.ObjOrEmpty("user"), r.Bool("must_change_password"));
        }

        FrameworkElement TotpStep(bool recovery = false)
        {
            var code = K.Input();
            code.FontSize = recovery ? 15 : 22;
            code.HorizontalContentAlignment = HorizontalAlignment.Center;
            if (!recovery) code.MaxLength = 6;
            var busy = false;
            async Task Submit()
            {
                if (busy) return;
                var c = code.Text.Trim().Replace(" ", "");
                if (c.Length == 0) return;
                busy = true;
                ShowError(null);
                try
                {
                    var r = await api!.Post("/api/auth/login/totp", Json.O("ticket", ticket, "code", c));
                    Finish(r);
                }
                catch (ApiException e)
                {
                    ShowError(e.Message);
                    code.SelectAll();
                }
                finally { busy = false; }
            }
            // 输满 6 位（含粘贴整串）自动提交
            code.TextChanged += (_, _) =>
            {
                if (!recovery && code.Text.Trim().Length == 6 && code.Text.Trim().All(char.IsDigit)) Ui.Run(Submit);
            };
            code.KeyDown += (_, e) =>
            {
                if (e.Key == Key.Enter) Ui.Run(Submit);
            };
            code.Loaded += (_, _) => code.Focus();
            var other = K.Link(recovery ? "使用验证码" : "使用恢复码", () => host.Content = TotpStep(!recovery));
            var back = K.Link("返回", () => host.Content = Form());
            return K.Col(14,
                K.Text(recovery ? "输入一个恢复码" : "输入验证器里的 6 位验证码", 14, Th.Text2),
                K.WithPlaceholder(code, recovery ? "恢复码" : ""),
                Wide(K.Btn("验证", () => Ui.Run(Submit), "primary")),
                K.Bar(back, null, other));
        }

        FrameworkElement Form()
        {
            loginBtn = Wide(K.Btn("登录", () => Ui.Run(DoLogin), "primary"));
            loginBtn.IsDefault = true;
            return K.Col(14,
                K.Field("服务器地址", serverField, "填写管理员给的地址，形如 host:8443#sha256-…（# 后面是服务器证书指纹）"),
                K.Field("用户名", user),
                K.Field("密码", pass),
                loginBtn);
        }

        host.Content = Form();
        var content = K.Col(14, host, err);
        if (!string.IsNullOrEmpty(message)) ShowError(message);
        var view = Shell("登录 Limon", content);
        view.Loaded += (_, _) =>
        {
            if (server.Text.Length == 0) server.Focus();
            else if (user.Text.Length == 0) user.Focus();
            else pass.Focus();
        };
        return view;
    }

    /// <summary>被管理员要求改密码时，登录后先进这里</summary>
    public static FrameworkElement ChangePassword(Api api, Action done, Action logout)
    {
        var oldp = new PasswordBox();
        var newp = new PasswordBox();
        var again = new PasswordBox();
        var err = new ContentControl();
        Button? ok = null;
        async Task Submit()
        {
            err.Content = null;
            if (newp.Password.Length < 10)
            {
                err.Content = K.ErrorBar("新密码至少 10 位");
                return;
            }
            if (newp.Password != again.Password)
            {
                err.Content = K.ErrorBar("两次输入的新密码不一样");
                return;
            }
            ok!.IsEnabled = false;
            try
            {
                await api.Post("/api/me/password", Json.O("old_password", oldp.Password, "new_password", newp.Password));
                done();
            }
            catch (ApiException e) { err.Content = K.ErrorBar(e.Message); }
            finally { ok!.IsEnabled = true; }
        }
        ok = Wide(K.Btn("修改并继续", () => Ui.Run(Submit), "primary"));
        ok.IsDefault = true;
        var content = K.Col(14, K.Field("当前密码", oldp), K.Field("新密码", newp), K.Field("再输一次新密码", again), err, ok, Center(K.Link("退出登录", logout)));
        var view = Shell("修改密码", content, "管理员要求你先修改初始密码");
        view.Loaded += (_, _) => oldp.Focus();
        return view;
    }

    /// <summary>
    /// 解锁遮罩（两步验证模式为「每次进入 App」）：设了 Windows Hello 且本机有密钥时先弹一次 Windows Hello，「改用验证码」切到验证码。
    /// </summary>
    public static FrameworkElement Unlock(Api api, string username, string tokenId, string? bioKeyId, Action done, Action logout)
    {
        var host = new ContentControl();
        var err = new ContentControl();
        var busy = false;

        async Task HelloUnlock()
        {
            if (busy) return;
            busy = true;
            err.Content = null;
            try
            {
                var ch = await api.Post("/api/auth/unlock/challenge");
                var tid = ch.Str("token_id") is { Length: > 0 } t ? t : tokenId;
                var msg = LimonClientMethods.UnlockMessage(tid, ch.Str("nonce"));
                MainWindow.Instance?.Activate();
                var sig = await Hello.Sign(tid, msg);
                await api.Post("/api/auth/unlock/biometric", Json.O("key_id", bioKeyId, "nonce", ch.Str("nonce"), "signature", Convert.ToBase64String(sig)));
                done();
            }
            catch (ApiException e) { err.Content = K.ErrorBar(e.Message); }
            catch (Exception e) { err.Content = K.ErrorBar(e.Message); }
            finally { busy = false; }
        }

        FrameworkElement HelloForm()
        {
            var b = Wide(K.Btn("使用 Windows Hello 解锁", () => Ui.Run(HelloUnlock), "primary", "fingerprint"));
            return K.Col(14, b, Center(K.Link("改用验证码", () => host.Content = CodeForm())));
        }

        FrameworkElement CodeForm()
        {
            var code = K.Input();
            code.FontSize = 22;
            code.MaxLength = 6;
            code.HorizontalContentAlignment = HorizontalAlignment.Center;
            async Task Submit()
            {
                var c = code.Text.Trim();
                if (busy || c.Length == 0) return;
                busy = true;
                err.Content = null;
                try
                {
                    await api.Post("/api/auth/unlock", Json.O("code", c));
                    done();
                }
                catch (ApiException e)
                {
                    err.Content = K.ErrorBar(e.Message);
                    code.SelectAll();
                }
                finally { busy = false; }
            }
            code.TextChanged += (_, _) =>
            {
                if (code.Text.Trim().Length == 6 && code.Text.Trim().All(char.IsDigit)) Ui.Run(Submit);
            };
            code.KeyDown += (_, e) =>
            {
                if (e.Key == Key.Enter) Ui.Run(Submit);
            };
            code.Loaded += (_, _) => code.Focus();
            return K.Col(14, K.Text("输入验证器里的 6 位验证码", 14, Th.Text2), code, Wide(K.Btn("解锁", () => Ui.Run(Submit), "primary")),
                bioKeyId != null ? Center(K.Link("使用 Windows Hello", () => host.Content = HelloForm())) : null);
        }

        host.Content = bioKeyId != null ? HelloForm() : CodeForm();
        var content = K.Col(14, host, err, Center(K.Link("退出登录", logout)));
        var view = Shell("Limon 已锁定", content, username);
        // 打开即自动弹一次 Windows Hello
        if (bioKeyId != null) view.Loaded += (_, _) => Ui.After(300, () => Ui.Run(HelloUnlock));
        return view;
    }
}
