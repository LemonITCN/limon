using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Imaging;

namespace Limon;

/// <summary>
/// 会话页（docs/ui.md 3.6）：顶栏标题（点击重命名）、会话设置、「...」菜单；中间对话区（WebView2 渲染器）；底部输入区。
/// SessionId 为 null 是新会话：中间显示示例提示，发出第一条消息时才建会话。
/// </summary>
internal sealed class ChatPage : Page
{
    public string? SessionId { get; private set; }
    private JObj? session;
    private ChatHost Chat => W.Chat!;

    // 消息：全部取回来放在这里，渲染器里只放最后一段，「加载更早」时往前补
    private List<JObj> all = new();
    private int shown;
    private const int PageSize = 150;

    // 输入区状态（新会话沿用上次的模型与 worker）
    private List<string> workers = new();
    private JObj? model;
    private string permission = "full";
    private List<string> disabledMcp = new();
    private readonly List<Attachment> attachments = new();
    private string? lastUserText;
    private List<string> lastUserAttachments = new();
    private bool busy;

    private readonly Grid body = new();
    private readonly Border chatArea = new();
    private TextBox input = null!;
    private readonly WrapPanel workerRow = new() { Margin = new Thickness(0, 0, 0, 6) };
    private readonly WrapPanel attachRow = new() { Margin = new Thickness(0, 0, 0, 6) };
    private readonly Border queuedHint = new() { Visibility = Visibility.Collapsed };
    private Button modelBtn = null!, mcpBtn = null!, permBtn = null!, sendBtn = null!;
    private SessionSettingsPanel? panel;
    private int mcpEnabled = -1;

    private sealed class Attachment
    {
        public string Id = "", Name = "", Mime = "";
        public long Size;
        public BitmapSource? Thumb;
        public bool Uploading = true;
        public string? Error;
    }

    /// <summary>新会话预先引用的 worker（worker 详情页「用它开新会话」）</summary>
    public List<string>? PresetWorkers;

    public ChatPage(string? sessionId) { SessionId = sessionId; }

    public override string NavKey => SessionId == null ? "new" : "session:" + SessionId;

    public override UIElement? Title
    {
        get
        {
            var title = SessionId == null ? "新会话" : (session?.Str("title") is { Length: > 0 } t ? t : "新会话");
            var tb = K.Text(title, 15, bold: true);
            tb.MaxWidth = 520;
            if (SessionId == null || session == null) return tb;
            var b = K.RowBtn(tb, () => SessionActions.Rename(W, session), new Thickness(8, 4, 8, 4));
            K.Tip(b, "点击重命名");
            return b;
        }
    }

    public override UIElement? Actions
    {
        get
        {
            var settings = K.IconBtn("panelRight", "会话设置", () =>
            {
                panel ??= new SessionSettingsPanel(this);
                panel.Refresh();
                W.ToggleRightPanel(panel);
            });
            if (SessionId == null || session == null) return settings;
            var more = K.IconBtn("more", "更多", null);
            more.Click += (_, _) =>
            {
                var m = new ContextMenu { PlacementTarget = more, Placement = PlacementMode.Bottom };
                m.Items.Add(K.Item("重命名", () => SessionActions.Rename(W, session!)));
                m.Items.Add(K.Item("删除会话", () => SessionActions.Delete(W, session!)));
                m.IsOpen = true;
            };
            return K.Row(2, settings, more);
        }
    }

    public override FrameworkElement Build()
    {
        var s = S;
        if (SessionId == null)
        {
            var st = Settings.Shared;
            model = st.LastModel;
            if (s.Model(model) == null) model = s.Models.FirstOrDefault(m => m.Str("kind", "chat") == "chat") is { } m0 ? Ref(m0) : null;
            workers = (PresetWorkers ?? st.LastWorkers).Where(s.Workers.ContainsKey).ToList();
            permission = st.LastPermission;
        }
        else
        {
            session = s.Session(SessionId);
            if (session != null) TakeSession(session);
        }

        body.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        body.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        body.Children.Add(chatArea);
        var composer = BuildComposer();
        Grid.SetRow(composer, 1);
        body.Children.Add(composer);
        body.AllowDrop = true;
        body.DragOver += (_, e) =>
        {
            e.Effects = e.Data.GetDataPresent(DataFormats.FileDrop) ? DragDropEffects.Copy : DragDropEffects.None;
            e.Handled = true;
        };
        body.Drop += (_, e) =>
        {
            if (e.Data.GetData(DataFormats.FileDrop) is string[] files) foreach (var f in files) AddFile(f);
        };

        s.SessionEvent += OnEvent;
        s.SessionUpdated += OnSessionUpdated;
        s.WorkersChanged += OnWorkersChanged;
        Chat.Message += OnRenderer;
        Chat.Ready += OnReady;

        if (SessionId == null) ShowEmpty();
        else
        {
            ShowChat();
            s.Api.Client.Subscribe(SessionId);
            Reload();
        }
        RefreshComposer();
        if (s.Models.Count == 0) Ui.Run(async () =>
        {
            try { await s.LoadModels(); } catch (ApiException) { }
            if (model == null && s.Models.FirstOrDefault(m => m.Str("kind", "chat") == "chat") is { } m1) model = Ref(m1);
            RefreshComposer();
        });
        body.Loaded += (_, _) => input.Focus();
        return body;
    }

    public override void Closed()
    {
        var s = W.State;
        if (s != null)
        {
            s.SessionEvent -= OnEvent;
            s.SessionUpdated -= OnSessionUpdated;
            s.WorkersChanged -= OnWorkersChanged;
            if (SessionId != null) s.Api.Client.Unsubscribe(SessionId);
        }
        if (W.Chat != null)
        {
            W.Chat.Message -= OnRenderer;
            W.Chat.Ready -= OnReady;
        }
    }

    private static JObj Ref(JObj m) => Json.O("provider_id", m.Str("provider_id"), "model_id", m.Str("model_id"));

    private void TakeSession(JObj ss)
    {
        session = ss;
        workers = ss.Strs("workers");
        model = ss.Obj("model");
        permission = ss.Str("permission", "full");
        disabledMcp = ss.Strs("disabled_mcp");
        busy = ss.Str("status") is "running" or "waiting_confirm";
    }

    // ---------------- 对话区 ----------------

    private void ShowEmpty()
    {
        var examples = workers.Count > 0
            ? new[] { "看看这台电脑的磁盘空间", "截个屏告诉我屏幕上有什么", "整理下载文件夹" }
            : new[] { "帮我写一封请假邮件", "解释一下什么是向量数据库", "把这段话翻译成英文" };
        var col = new StackPanel { HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center, Width = 420 };
        col.Children.Add(K.Margin(new Image { Source = AppIcon.Image, Width = 44, Height = 44 }, 0, 0, 0, 12));
        col.Children.Add(K.Margin(new TextBlock { Text = "有什么可以帮你？", FontSize = 18, FontWeight = FontWeights.SemiBold, Foreground = Th.Text, HorizontalAlignment = HorizontalAlignment.Center }, 0, 0, 0, 18));
        foreach (var ex in examples)
        {
            var b = K.RowBtn(K.Bar(K.Icon("sparkles", 15, Th.Accent), K.Text(ex, 14), K.Icon("arrowRight", 14, Th.Text3), 10), () =>
            {
                input.Text = ex;
                input.CaretIndex = ex.Length;
                input.Focus();
            }, new Thickness(14, 10, 14, 10));
            b.Background = Th.Bg2;
            b.Margin = new Thickness(0, 0, 0, 8);
            col.Children.Add(b);
        }
        chatArea.Child = col;
    }

    private void ShowChat()
    {
        chatArea.Child = Chat.Element;
        Chat.SetVisible(true);
        Chat.ClearPending();
        Chat.ApplyTheme();
        Chat.Call("clear");
    }

    /// <summary>网页（重新）就绪：重推主题、worker 名字、消息</summary>
    private void OnReady()
    {
        if (SessionId == null) return;
        Chat.ApplyTheme();
        PushWorkers();
        PushAll();
    }

    private void PushWorkers()
    {
        var map = new JObj();
        foreach (var kv in S.Workers) map[kv.Key] = kv.Value.Str("name");
        Chat.Call("setWorkers", map);
    }

    private void PushAll()
    {
        shown = Math.Min(all.Count, PageSize);
        Chat.Call("setMessages", Json.A(all.Skip(all.Count - shown)), shown < all.Count);
        Chat.Call("setBusy", busy);
        Chat.Call("setPendingConfirm", session?.Obj("pending_confirm"));
    }

    /// <summary>重新取会话与全部消息（打开会话、解锁后、重连后）</summary>
    public void Reload()
    {
        var sid = SessionId;
        if (sid == null) return;
        Ui.Run(async () =>
        {
            try
            {
                var ss = await S.Api.Get($"/api/sessions/{sid}");
                var list = new List<JObj>();
                long after = 0;
                for (var page = 0; page < 25; page++)
                {
                    var part = (await S.Api.GetList($"/api/sessions/{sid}/messages?after_seq={after}&limit=200")).Objs().ToList();
                    list.AddRange(part);
                    if (part.Count < 200) break;
                    after = part.Last().Long("seq");
                }
                if (SessionId != sid || W.Current != this) return;
                TakeSession(ss);
                S.UpsertSession(ss);
                all = list;
                RememberLastUser();
                PushWorkers();
                PushAll();
                RefreshComposer();
                RefreshHeader();
            }
            catch (ApiException e)
            {
                if (e.Code == "not_found")
                {
                    W.ShowToast("会话已删除");
                    W.NewSession();
                }
                else W.ShowToast(e.Message);
            }
        });
    }

    private void RememberLastUser()
    {
        var u = all.LastOrDefault(m => m.Str("role") == "user");
        if (u == null) return;
        lastUserText = u.Str("text");
        lastUserAttachments = u.ArrOrEmpty("attachments").Objs().Select(a => a.Str("id")).ToList();
    }

    private void OnEvent(string sid, JObj ev)
    {
        if (sid != SessionId) return;
        switch (ev.Str("kind"))
        {
            case "run_started":
                SetBusy(true);
                break;
            case "run_finished":
                SetBusy(false);
                break;
            case "message":
                var m = ev.ObjOrEmpty("message");
                var i = all.FindIndex(x => x.Str("id") == m.Str("id"));
                if (i >= 0) all[i] = m;
                else
                {
                    all.Add(m);
                    shown++;
                }
                if (m.Str("role") == "user") RememberLastUser();
                break;
        }
        Chat.Call("event", ev);
    }

    private void OnSessionUpdated(JObj ss)
    {
        if (ss.Str("id") != SessionId) return;
        var oldTitle = session?.Str("title");
        TakeSession(ss);
        SetBusy(busy);
        if (oldTitle != ss.Str("title")) RefreshHeader();
        RefreshComposer();
        panel?.Refresh();
    }

    private void OnWorkersChanged()
    {
        if (SessionId != null) PushWorkers();
        RefreshWorkers();
        panel?.Refresh();
    }

    private void SetBusy(bool b)
    {
        busy = b;
        if (!b) queuedHint.Visibility = Visibility.Collapsed;
        RefreshSend();
    }

    // ---------------- 网页消息 ----------------

    private void OnRenderer(JObj m)
    {
        if (W.Current != this) return;
        var s = S;
        switch (m.Str("type"))
        {
            case "needImage":
                var id = m.Str("id");
                var thumb = m.Bool("thumb");
                Ui.Run(async () =>
                {
                    try
                    {
                        var bytes = await s.Api.Download($"/api/attachments/{id}" + (thumb ? "?thumb=1" : ""));
                        Chat.Call("setImage", id, "data:" + SniffMime(bytes) + ";base64," + Convert.ToBase64String(bytes));
                    }
                    catch (ApiException e) { Log.Error("下载图片失败：" + e.Message); }
                });
                break;
            case "openImage":
                ImageViewer.Open(W, s.Api, m.Str("id"), m.Str("name"));
                break;
            case "confirm":
                Ui.Run(async () =>
                {
                    try { await s.Api.Post($"/api/sessions/{SessionId}/confirm", Json.O("confirm_id", m.Str("id"), "approve", m.Bool("approve"))); }
                    catch (ApiException e) { W.ShowToast(e.Message); }
                });
                break;
            case "retry":
                if (lastUserText != null) Ui.Run(() => SendRaw(lastUserText, lastUserAttachments));
                break;
            case "loadMore":
                if (shown < all.Count)
                {
                    var take = Math.Min(PageSize, all.Count - shown);
                    var part = all.Skip(all.Count - shown - take).Take(take);
                    shown += take;
                    Chat.Call("prependMessages", Json.A(part), shown < all.Count);
                }
                break;
            case "copy":
                W.ShowToast(Ui.CopyText(m.Str("text")) ? "已复制" : "复制失败");
                break;
            case "openLink":
                var url = m.Str("url");
                if (url.StartsWith("http://", StringComparison.OrdinalIgnoreCase) || url.StartsWith("https://", StringComparison.OrdinalIgnoreCase)) Ui.OpenUrl(url);
                break;
            case "download":
                SaveAttachment(m.Str("id"), m.Str("name"));
                break;
        }
    }

    private void SaveAttachment(string id, string name)
    {
        var dlg = new Microsoft.Win32.SaveFileDialog { FileName = name.Length > 0 ? name : "attachment" };
        if (dlg.ShowDialog(W) != true) return;
        Ui.Run(async () =>
        {
            try
            {
                var bytes = await S.Api.Download($"/api/attachments/{id}");
                File.WriteAllBytes(dlg.FileName, bytes);
                W.ShowToast("已保存");
            }
            catch (Exception e) { W.ShowToast(e is ApiException a ? a.Message : "保存失败：" + e.Message); }
        });
    }

    public static string SniffMime(byte[] b)
    {
        if (b.Length > 8 && b[0] == 0x89 && b[1] == 0x50) return "image/png";
        if (b.Length > 3 && b[0] == 0xFF && b[1] == 0xD8) return "image/jpeg";
        if (b.Length > 6 && b[0] == 'G' && b[1] == 'I' && b[2] == 'F') return "image/gif";
        if (b.Length > 12 && b[8] == 'W' && b[9] == 'E' && b[10] == 'B' && b[11] == 'P') return "image/webp";
        return "image/png";
    }

    // ---------------- 输入区 ----------------

    private FrameworkElement BuildComposer()
    {
        input = new TextBox
        {
            AcceptsReturn = true, TextWrapping = TextWrapping.Wrap, VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            BorderThickness = new Thickness(0), Background = Brushes.Transparent, Padding = new Thickness(2, 6, 2, 6), FontSize = Th.FontSize,
            MaxHeight = 8 * 20 + 12, MinHeight = 32, VerticalContentAlignment = VerticalAlignment.Top,
        };
        input.PreviewKeyDown += OnInputKey;
        input.TextChanged += (_, _) =>
        {
            RefreshSend();
            // 打 @ 弹出 worker 选择
            var ci = input.CaretIndex;
            if (ci > 0 && input.Text[ci - 1] == '@' && (ci == 1 || char.IsWhiteSpace(input.Text[ci - 2])))
            {
                input.Text = input.Text.Remove(ci - 1, 1);
                input.CaretIndex = ci - 1;
                OpenWorkerMenu(input);
            }
        };
        DataObject.AddPastingHandler(input, OnPaste);
        input.PreviewKeyDown += (_, e) =>
        {
            if (e.Key == Key.V && Keyboard.Modifiers == ModifierKeys.Control && Clipboard.ContainsImage() && !Clipboard.ContainsText())
            {
                PasteImage();
                e.Handled = true;
            }
        };

        var plus = K.IconBtn("plus", "添加图片或文件", null, 19);
        plus.Click += (_, _) => PickFiles();
        sendBtn = new Button { Style = Styles.Get("l.IconBtn"), Width = 34, Height = 34, Padding = new Thickness(0) };
        sendBtn.Click += (_, _) => OnSendClick();

        modelBtn = K.Dropdown(ModelLabel, ModelMenu);
        modelBtn.BorderThickness = new Thickness(0);
        modelBtn.Background = Brushes.Transparent;
        mcpBtn = new Button { Style = Styles.Get("l.IconBtn"), Padding = new Thickness(8, 5, 8, 5) };
        mcpBtn.Click += (_, _) => Ui.Run(OpenMcpMenu);
        K.Tip(mcpBtn, "MCP 插件");
        permBtn = K.Dropdown(PermLabel, PermMenu);
        permBtn.BorderThickness = new Thickness(0);
        permBtn.Background = Brushes.Transparent;

        var inputRow = K.Bar(plus, K.WithPlaceholder(input, "给 Limon 发消息"), sendBtn, 6);
        var toolsRow = K.Row(4, modelBtn, mcpBtn, permBtn);
        var box = new Border
        {
            Background = Th.Card, BorderBrush = Th.Sep, BorderThickness = new Thickness(1), CornerRadius = new CornerRadius(14),
            Padding = new Thickness(10, 8, 10, 6), Child = K.Col(4, attachRow, inputRow, toolsRow),
        };
        queuedHint.Child = K.Muted("排队中：当前这一轮结束后发送", 12);
        queuedHint.Margin = new Thickness(6, 0, 0, 4);
        var col = K.Col(0, workerRow, queuedHint, box);
        return new Border { Child = new Border { Child = col, MaxWidth = 860 }, Padding = new Thickness(16, 6, 16, 14) };
    }

    private void OnInputKey(object sender, KeyEventArgs e)
    {
        if (e.Key != Key.Enter) return;
        var mods = Keyboard.Modifiers;
        var ctrlMode = Settings.Shared.SendKey == "ctrl_enter";
        var send = ctrlMode ? mods == ModifierKeys.Control : mods == ModifierKeys.None;
        if (send)
        {
            e.Handled = true;
            Send();
        }
        else if (ctrlMode && mods == ModifierKeys.None) { }
        else if (!ctrlMode && mods == ModifierKeys.Shift) { }
    }

    private void RefreshComposer()
    {
        if (modelBtn == null) return;
        RefreshWorkers();
        K.RefreshDropdown(modelBtn);
        K.RefreshDropdown(permBtn);
        RefreshMcpButton();
        RefreshAttachments();
        RefreshSend();
    }

    private bool CanSend => input.Text.Trim().Length > 0 && attachments.All(a => !a.Uploading && a.Error == null) && model != null;

    private void RefreshSend()
    {
        if (sendBtn == null) return;
        if (busy && input.Text.Trim().Length == 0)
        {
            sendBtn.Content = new Border { Width = 30, Height = 30, CornerRadius = new CornerRadius(15), Background = Th.Text, Child = K.Icon("Fillstop", 12, Th.Bg) };
            sendBtn.IsEnabled = true;
            K.Tip(sendBtn, "停止");
            return;
        }
        var ok = CanSend;
        sendBtn.Content = new Border { Width = 30, Height = 30, CornerRadius = new CornerRadius(15), Background = ok ? Th.Primary : Th.Bg2, Child = K.Icon("arrowUp", 16, ok ? Th.OnPrimary : Th.Text3, 2.2) };
        sendBtn.IsEnabled = ok;
        K.Tip(sendBtn, model == null ? "没有可用的模型，请联系管理员" : "发送");
    }

    private void OnSendClick()
    {
        if (busy && input.Text.Trim().Length == 0)
        {
            Ui.Run(async () =>
            {
                try { await S.Api.Post($"/api/sessions/{SessionId}/cancel"); }
                catch (ApiException e) { W.ShowToast(e.Message); }
            });
            return;
        }
        Send();
    }

    private void Send()
    {
        if (!CanSend) return;
        var text = input.Text.Trim();
        var ids = attachments.Select(a => a.Id).ToList();
        input.Text = "";
        attachments.Clear();
        RefreshAttachments();
        Ui.Run(() => SendRaw(text, ids, restoreOnError: true));
    }

    private async Task SendRaw(string text, List<string> ids, bool restoreOnError = false)
    {
        var s = S;
        try
        {
            if (SessionId == null)
            {
                // 新会话：先建会话，再发第一条
                var body = Json.O("model", model, "permission", permission, "workers", Json.A(workers), "disabled_mcp", Json.A(disabledMcp));
                var ss = await s.Api.Post("/api/sessions", body);
                Settings.Shared.LastModel = model;
                Settings.Shared.LastWorkers = workers;
                Settings.Shared.LastPermission = permission;
                SessionId = ss.Str("id");
                TakeSession(ss);
                s.UpsertSession(ss);
                s.OpenSessionId = SessionId;
                s.Api.Client.Subscribe(SessionId!);
                all.Clear();
                ShowChat();
                PushWorkers();
                PushAll();
                RefreshHeader();
                W.RefreshHeader();
            }
            var m = await s.Api.Post($"/api/sessions/{SessionId}/messages", Json.O("text", text, "attachments", Json.A(ids)));
            lastUserText = text;
            lastUserAttachments = ids;
            if (m.Bool("queued")) queuedHint.Visibility = Visibility.Visible;
            if (!all.Any(x => x.Str("id") == m.Str("id")))
            {
                all.Add(m);
                shown++;
                Chat.Call("upsertMessage", m);
            }
            Chat.Call("scrollToBottom");
        }
        catch (ApiException e)
        {
            W.ShowToast(e.Message);
            if (restoreOnError && input.Text.Length == 0) input.Text = text;
        }
    }

    // ---------- worker ----------

    private void RefreshWorkers()
    {
        workerRow.Children.Clear();
        var s = S;
        foreach (var id in workers)
        {
            var online = s.Workers.TryGetValue(id, out var wi) && wi.Bool("online");
            var name = s.WorkerName(id);
            var wid = id;
            var x = K.IconBtn("close", "不再引用", () => SetWorkers(workers.Where(v => v != wid).ToList()), 12);
            x.Padding = new Thickness(2);
            var os = wi?.Str("os") ?? "";
            var chip = new Border
            {
                Background = Th.Bg2, CornerRadius = new CornerRadius(8), Padding = new Thickness(8, 3, 4, 3), Margin = new Thickness(0, 0, 6, 4),
                Opacity = online ? 1 : 0.6,
                Child = K.Row(5, K.Icon(Fmt.OsIcon(os), 13, Th.Text2), K.Text(name, 13), K.Dot(online ? Th.Success : Th.Text3, 6), online ? null : K.Text("离线", 12, Th.Text3), x),
            };
            workerRow.Children.Add(chip);
        }
        var add = K.Btn("Worker", null, "ghost", "plus");
        add.Padding = new Thickness(8, 3, 8, 3);
        add.Click += (_, _) => OpenWorkerMenu(add);
        K.Tip(add, "引用 worker（也可以在输入框里打 @）");
        workerRow.Children.Add(add);
    }

    private void OpenWorkerMenu(UIElement target)
    {
        var s = S;
        var m = new ContextMenu { PlacementTarget = target, Placement = target == input ? PlacementMode.Top : PlacementMode.Bottom };
        if (s.Workers.Count == 0) m.Items.Add(K.Item("没有分配给你的 worker", null, enabled: false));
        foreach (var w in s.Workers.Values.OrderByDescending(v => v.Bool("online")).ThenBy(v => v.Str("name")))
        {
            var id = w.Str("id");
            var online = w.Bool("online");
            var item = new MenuItem
            {
                Header = K.Row(8, K.Icon(Fmt.OsIcon(w.Str("os")), 14, Th.Text2), K.Text(w.Str("name"), 13), K.Dot(online ? Th.Success : Th.Text3, 6), K.Text(online ? "在线" : "离线", 12, Th.Text3)),
                IsCheckable = true, IsChecked = workers.Contains(id), StaysOpenOnClick = true,
            };
            item.Click += (_, _) => SetWorkers(item.IsChecked ? workers.Concat(new[] { id }).Distinct().ToList() : workers.Where(v => v != id).ToList());
            m.Items.Add(item);
        }
        m.IsOpen = true;
    }

    public void SetWorkers(List<string> list)
    {
        workers = list;
        mcpEnabled = -1;
        RefreshWorkers();
        RefreshMcpButton();
        if (SessionId == null)
        {
            ShowEmpty();
            return;
        }
        Patch(Json.O("workers", Json.A(list)));
    }

    private void Patch(JObj body)
    {
        var sid = SessionId;
        if (sid == null) return;
        Ui.Run(async () =>
        {
            try { S.UpsertSession(await S.Api.Patch($"/api/sessions/{sid}", body)); }
            catch (ApiException e)
            {
                W.ShowToast(e.Message);
                if (S.Session(sid) is { } ss) OnSessionUpdated(ss);
            }
        });
    }

    // ---------- 模型 ----------

    private UIElement ModelLabel()
    {
        var m = S.Model(model);
        var name = m?.Str("name") is { Length: > 0 } n ? n : model?.Str("model_id") is { Length: > 0 } id ? id : "选择模型";
        return K.Row(6, K.Icon("sparkles", 14, Th.Text2), K.Text(name, 13, Th.Text2));
    }

    private ContextMenu ModelMenu()
    {
        var m = new ContextMenu();
        var s = S;
        if (s.Models.Count == 0) m.Items.Add(K.Item("没有可用的模型，请联系管理员", null, enabled: false));
        foreach (var g in s.Models.GroupBy(x => x.Str("provider_name")))
        {
            m.Items.Add(K.GroupHeader(g.Key));
            foreach (var x in g)
            {
                var r = Ref(x);
                var tags = K.Row(4, x.Bool("vision") ? K.Chip("看图") : null, x.Str("kind") == "image" ? K.Chip("画图") : null);
                var it = new MenuItem { Header = K.Row(8, K.Text(x.Str("name") is { Length: > 0 } nm ? nm : x.Str("model_id"), 13), tags), IsChecked = Json.DeepEquals(r, model) };
                it.Click += (_, _) => SetModel(r);
                m.Items.Add(it);
            }
        }
        return m;
    }

    public void SetModel(JObj r)
    {
        model = r;
        K.RefreshDropdown(modelBtn);
        RefreshSend();
        if (SessionId == null) Settings.Shared.LastModel = r;
        else Patch(Json.O("model", r));
    }

    // ---------- 档位 ----------

    private UIElement PermLabel() => K.Row(6, K.Icon(Fmt.PermissionIcon(permission), 14, permission == "full" ? Th.Text2 : Th.Accent), K.Text(Fmt.PermissionShort(permission), 13, Th.Text2));

    private ContextMenu PermMenu()
    {
        var m = new ContextMenu();
        foreach (var p in Fmt.Permissions)
        {
            var it = new MenuItem { Header = K.Row(8, K.Icon(Fmt.PermissionIcon(p), 14, Th.Text2), K.Text(Fmt.PermissionLabel(p), 13)), IsChecked = p == permission };
            var pp = p;
            it.Click += (_, _) => SetPermission(pp);
            m.Items.Add(it);
        }
        return m;
    }

    public void SetPermission(string p)
    {
        permission = p;
        K.RefreshDropdown(permBtn);
        if (SessionId == null) Settings.Shared.LastPermission = p;
        else Patch(Json.O("permission", p));
    }

    // ---------- MCP ----------

    /// <summary>这个会话可选的全部 MCP：已有会话用 /api/sessions/{id}/mcp；新会话用服务器的 + 每台引用 worker 的</summary>
    public async Task<List<JObj>> LoadMcp()
    {
        var s = S;
        if (SessionId != null) return (await s.Api.GetList($"/api/sessions/{SessionId}/mcp")).Objs().ToList();
        var list = (await s.Api.GetList("/api/mcp")).Objs().ToList();
        foreach (var wid in workers)
        {
            try { list.AddRange((await s.Api.GetList($"/api/workers/{wid}/mcp")).Objs()); }
            catch (ApiException) { }
        }
        return list;
    }

    public bool McpOn(JObj m) => m.Bool("enabled", true) && !disabledMcp.Contains(m.Str("id"));

    public void SetMcp(string id, bool on)
    {
        disabledMcp = on ? disabledMcp.Where(x => x != id).ToList() : disabledMcp.Concat(new[] { id }).Distinct().ToList();
        mcpEnabled = -1;
        RefreshMcpButton();
        if (SessionId != null) Patch(Json.O("disabled_mcp", Json.A(disabledMcp)));
    }

    private void RefreshMcpButton()
    {
        mcpBtn.Content = K.Row(5, K.Icon("plug", 14, Th.Text2), K.Text(mcpEnabled >= 0 ? $"MCP {mcpEnabled}" : "MCP", 13, Th.Text2));
        if (mcpEnabled < 0)
        {
            mcpEnabled = 0;
            Ui.Run(async () =>
            {
                try
                {
                    var list = await LoadMcp();
                    mcpEnabled = list.Count(McpOn);
                    mcpBtn.Content = K.Row(5, K.Icon("plug", 14, Th.Text2), K.Text($"MCP {mcpEnabled}", 13, Th.Text2));
                }
                catch (ApiException) { }
            });
        }
    }

    public static string McpGroup(JObj m, AppState s) => m.Str("scope") == "worker" ? s.WorkerName(m.Str("worker_id")) : "服务器";

    private async Task OpenMcpMenu()
    {
        List<JObj> list;
        try { list = await LoadMcp(); }
        catch (ApiException e)
        {
            W.ShowToast(e.Message);
            return;
        }
        var m = new ContextMenu { PlacementTarget = mcpBtn, Placement = PlacementMode.Top };
        if (list.Count == 0) m.Items.Add(K.Item("没有可用的 MCP", null, enabled: false));
        foreach (var g in list.GroupBy(x => McpGroup(x, S)))
        {
            m.Items.Add(K.GroupHeader(g.Key));
            foreach (var x in g)
            {
                var id = x.Str("id");
                var st = x.ObjOrEmpty("status");
                var usable = x.Bool("enabled", true);
                var it = new MenuItem
                {
                    Header = K.Row(8, K.Text(x.Str("name"), 13), K.Muted($"{st.ArrOrEmpty("tools").Count} 个工具", 12)),
                    IsCheckable = true, IsChecked = McpOn(x), StaysOpenOnClick = true, IsEnabled = usable,
                };
                it.Click += (_, _) => SetMcp(id, it.IsChecked);
                m.Items.Add(it);
            }
        }
        m.IsOpen = true;
    }

    // ---------- 附件 ----------

    private void PickFiles()
    {
        var dlg = new Microsoft.Win32.OpenFileDialog
        {
            Multiselect = true, Title = "添加图片或文件",
            Filter = "图片|*.png;*.jpg;*.jpeg;*.gif;*.webp;*.bmp|全部文件|*.*",
        };
        if (dlg.ShowDialog(W) != true) return;
        foreach (var f in dlg.FileNames) AddFile(f);
    }

    private static string MimeOf(string path) => IOPath.GetExtension(path).ToLowerInvariant() switch
    {
        ".png" => "image/png",
        ".jpg" or ".jpeg" => "image/jpeg",
        ".gif" => "image/gif",
        ".webp" => "image/webp",
        ".bmp" => "image/bmp",
        ".pdf" => "application/pdf",
        ".txt" or ".md" or ".log" => "text/plain",
        ".csv" => "text/csv",
        ".json" => "application/json",
        ".docx" => "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
        ".xlsx" => "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
        _ => "application/octet-stream",
    };

    private void AddFile(string path)
    {
        byte[] data;
        try
        {
            var fi = new FileInfo(path);
            if (!fi.Exists) return;
            if (fi.Length > 10 << 20)
            {
                W.ShowToast($"「{fi.Name}」超过 10 MB，不能上传");
                return;
            }
            data = File.ReadAllBytes(path);
        }
        catch (Exception e)
        {
            W.ShowToast("读取文件失败：" + e.Message);
            return;
        }
        Upload(IOPath.GetFileName(path), MimeOf(path), data);
    }

    private void OnPaste(object sender, DataObjectPastingEventArgs e)
    {
        if (e.DataObject.GetDataPresent(DataFormats.FileDrop) && e.DataObject.GetData(DataFormats.FileDrop) is string[] files)
        {
            foreach (var f in files) AddFile(f);
            e.CancelCommand();
        }
    }

    private void PasteImage()
    {
        try
        {
            var img = Clipboard.GetImage();
            if (img == null) return;
            var enc = new PngBitmapEncoder();
            enc.Frames.Add(BitmapFrame.Create(img));
            using var ms = new MemoryStream();
            enc.Save(ms);
            Upload($"粘贴的图片 {DateTime.Now:HHmmss}.png", "image/png", ms.ToArray());
        }
        catch (Exception e) { W.ShowToast("粘贴图片失败：" + e.Message); }
    }

    private void Upload(string name, string mime, byte[] data)
    {
        var a = new Attachment { Name = name, Mime = mime, Size = data.Length };
        if (mime.StartsWith("image/", StringComparison.Ordinal))
        {
            try
            {
                var bi = new BitmapImage();
                bi.BeginInit();
                bi.StreamSource = new MemoryStream(data);
                bi.DecodePixelHeight = 96;
                bi.CacheOption = BitmapCacheOption.OnLoad;
                bi.EndInit();
                bi.Freeze();
                a.Thumb = bi;
            }
            catch { }
        }
        attachments.Add(a);
        RefreshAttachments();
        RefreshSend();
        Ui.Run(async () =>
        {
            try
            {
                var r = await S.Api.Upload(name, mime, data);
                a.Id = r.Str("id");
            }
            catch (ApiException e)
            {
                a.Error = e.Message;
                W.ShowToast($"「{name}」上传失败：{e.Message}");
            }
            a.Uploading = false;
            RefreshAttachments();
            RefreshSend();
        });
    }

    private void RefreshAttachments()
    {
        attachRow.Children.Clear();
        attachRow.Visibility = attachments.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
        foreach (var a in attachments)
        {
            var aa = a;
            UIElement preview = a.Thumb != null
                ? new Border { Width = 48, Height = 48, CornerRadius = new CornerRadius(8), Background = new ImageBrush(a.Thumb) { Stretch = Stretch.UniformToFill } }
                : new Border { Height = 48, MaxWidth = 180, CornerRadius = new CornerRadius(8), Background = Th.Bg2, Padding = new Thickness(8, 0, 8, 0), Child = K.Row(6, K.Icon("file", 16, Th.Text2), K.Col(0, K.Text(a.Name, 12), K.Muted(Fmt.Size(a.Size), 11))) };
        var g = new Grid { Margin = new Thickness(0, 0, 8, 0) };
            g.Children.Add(preview);
            if (a.Uploading) g.Children.Add(new Border { Background = Th.Scrim, CornerRadius = new CornerRadius(8), Child = K.Spinner(16, Brushes.White) });
            if (a.Error != null) g.Children.Add(new Border { BorderBrush = Th.Danger, BorderThickness = new Thickness(2), CornerRadius = new CornerRadius(8) });
            var x = K.IconBtn("close", "移除", () =>
            {
                attachments.Remove(aa);
                RefreshAttachments();
                RefreshSend();
            }, 10, Brushes.White);
            x.Padding = new Thickness(2);
            x.HorizontalAlignment = HorizontalAlignment.Right;
            x.VerticalAlignment = VerticalAlignment.Top;
            x.Margin = new Thickness(0, -4, -4, 0);
            x.Background = Th.B(0xCC1F2328u);
            g.Children.Add(x);
            if (a.Error != null) K.Tip(g, a.Error);
            attachRow.Children.Add(g);
        }
    }

    // ---------- 给会话设置面板用 ----------

    public List<string> Workers => workers;
    public JObj? ModelRef => model;
    public string Permission => permission;
}

/// <summary>会话设置面板（docs/ui.md 3.6）：引用的 worker、MCP 开关、模型、档位。宽屏停靠在右侧，否则右侧浮层。</summary>
internal sealed class SessionSettingsPanel : Border
{
    private readonly ChatPage page;
    private readonly StackPanel col = new() { Margin = new Thickness(16, 12, 16, 16) };

    public SessionSettingsPanel(ChatPage page)
    {
        this.page = page;
        Background = Th.Bg;
        var close = K.IconBtn("close", "关闭", () => page.W.CloseRightPanel(), 16);
        var head = K.Bar(null, K.Title("会话设置", 15), close);
        head.Margin = new Thickness(16, 10, 10, 6);
        Child = K.Stack(head, K.Scroll(col), null);
    }

    public void Refresh()
    {
        var s = page.W.State;
        if (s == null) return;
        col.Children.Clear();
        col.Children.Add(K.Text("引用的 Worker", 13, Th.Text2, bold: true));
        if (s.Workers.Count == 0) col.Children.Add(K.Margin(K.Muted("没有分配给你的 worker", 13), 0, 6, 0, 0));
        foreach (var w in s.Workers.Values.OrderByDescending(v => v.Bool("online")).ThenBy(v => v.Str("name")))
        {
            var id = w.Str("id");
            var on = w.Bool("online");
            var c = new CheckBox
            {
                IsChecked = page.Workers.Contains(id), Margin = new Thickness(0, 6, 0, 0),
                Content = K.Row(6, K.Icon(Fmt.OsIcon(w.Str("os")), 14, Th.Text2), K.Text(w.Str("name"), 13), K.Dot(on ? Th.Success : Th.Text3, 6)),
            };
            c.Click += (_, _) => page.SetWorkers(c.IsChecked == true ? page.Workers.Concat(new[] { id }).Distinct().ToList() : page.Workers.Where(x => x != id).ToList());
            col.Children.Add(c);
        }

        col.Children.Add(K.Margin(K.Text("模型", 13, Th.Text2, bold: true), 0, 18, 0, 6));
        var model = s.Model(page.ModelRef);
        var mb = K.Dropdown(() => K.Text(model?.Str("name") ?? page.ModelRef?.Str("model_id") ?? "选择模型", 13), () =>
        {
            var m = new ContextMenu();
            foreach (var g in s.Models.GroupBy(x => x.Str("provider_name")))
            {
                m.Items.Add(K.GroupHeader(g.Key));
                foreach (var x in g)
                {
                    var r = Json.O("provider_id", x.Str("provider_id"), "model_id", x.Str("model_id"));
                    m.Items.Add(K.Item(x.Str("name") + (x.Bool("vision") ? "（看图）" : "") + (x.Str("kind") == "image" ? "（画图）" : ""), () =>
                    {
                        page.SetModel(r);
                        Refresh();
                    }, Json.DeepEquals(r, page.ModelRef)));
                }
            }
            return m;
        });
        mb.HorizontalAlignment = HorizontalAlignment.Stretch;
        col.Children.Add(mb);

        col.Children.Add(K.Margin(K.Text("权限档位", 13, Th.Text2, bold: true), 0, 18, 0, 6));
        foreach (var p in Fmt.Permissions)
        {
            var rb = new RadioButtonRow(Fmt.PermissionLabel(p), Fmt.PermissionIcon(p), page.Permission == p, () =>
            {
                page.SetPermission(p);
                Refresh();
            });
            col.Children.Add(rb);
        }

        col.Children.Add(K.Margin(K.Text("MCP", 13, Th.Text2, bold: true), 0, 18, 0, 6));
        var mcpHost = new StackPanel();
        mcpHost.Children.Add(K.Spinner(14));
        col.Children.Add(mcpHost);
        Ui.Run(async () =>
        {
            try
            {
                var list = await page.LoadMcp();
                mcpHost.Children.Clear();
                if (list.Count == 0) mcpHost.Children.Add(K.Muted("没有可用的 MCP", 13));
                foreach (var g in list.GroupBy(x => ChatPage.McpGroup(x, s)))
                {
                    mcpHost.Children.Add(K.Margin(K.Muted(g.Key, 12), 0, 6, 0, 2));
                    foreach (var x in g)
                    {
                        var id = x.Str("id");
                        var sw = K.Switch(page.McpOn(x), on => page.SetMcp(id, on));
                        sw.IsEnabled = x.Bool("enabled", true);
                        var row = K.Bar(null, K.Col(0, K.Text(x.Str("name"), 13), K.Muted(Fmt.McpStateLabel(x.ObjOrEmpty("status").Str("state")) + " · " + x.ObjOrEmpty("status").ArrOrEmpty("tools").Count + " 个工具", 11.5)), sw);
                        row.Margin = new Thickness(0, 4, 0, 4);
                        mcpHost.Children.Add(row);
                    }
                }
            }
            catch (ApiException e)
            {
                mcpHost.Children.Clear();
                mcpHost.Children.Add(K.Muted(e.Message, 12, wrap: true));
            }
        });
    }

    /// <summary>单选行（图标 + 文字 + 选中勾）</summary>
    private sealed class RadioButtonRow : Button
    {
        public RadioButtonRow(string text, string icon, bool on, Action click)
        {
            Style = Styles.Get("l.RowBtn");
            Padding = new Thickness(8, 6, 8, 6);
            Content = K.Bar(K.Icon(icon, 15, on ? Th.Accent : Th.Text2), K.Text(text, 13), on ? K.Icon("check", 14, Th.Accent) : null, 8);
            if (on) Background = Th.Selection;
            Click += (_, _) => click();
        }
    }
}
