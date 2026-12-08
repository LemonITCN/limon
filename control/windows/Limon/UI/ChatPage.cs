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

    // 消息：先取最新一页（before_seq），「加载更早」时再往前翻一页
    private List<JObj> all = new();
    private bool hasMore, loadingMore;
    private const int PageSize = 100;

    // 输入区状态（新会话沿用上次的模型与 worker）
    private List<string> workers = new();
    private JObj? model;
    private string permission = "full";
    private List<string> disabledMcp = new();
    /// <summary>智能体（null 是默认的 Limon）、记忆开关、引用的 worker 文件、附件转存</summary>
    private string? agentId;
    private bool useMemory = true, contributeMemory = true;
    /// <summary>联网搜索开关（默认开）</summary>
    private bool webSearch = true;
    /// <summary>思考等级（空 = 模型默认）</summary>
    private string reasoningEffort = "";
    private readonly List<JObj> refs = new();
    private bool deliverOn;
    private string? deliverWorker;
    private readonly List<Attachment> attachments = new();
    private string? lastUserText;
    private List<string> lastUserAttachments = new();
    private bool busy;

    private readonly Grid body = new();
    private readonly Border chatArea = new();
    private TextBox input = null!;
    private readonly WrapPanel workerRow = new() { Margin = new Thickness(0, 0, 0, 6) };
    private readonly WrapPanel attachRow = new() { Margin = new Thickness(0, 0, 0, 6) };
    private readonly WrapPanel refsRow = new() { Margin = new Thickness(0, 0, 0, 6) };
    private readonly ContentControl deliverRow = new();
    private readonly Border queuedHint = new() { Visibility = Visibility.Collapsed };
    private Button modelBtn = null!, mcpBtn = null!, permBtn = null!, sendBtn = null!;
    private SessionSettingsPanel? panel;
    private int mcpEnabled = -1;

    private sealed class Attachment
    {
        public string Id = "", Name = "", Mime = "";
        public long Size;
        public BitmapSource? Thumb;
        public long Sent;
        public bool Uploading = true;
        public string? Error;
    }

    /// <summary>新会话预先引用的 worker（worker 详情页「用它开新会话」）</summary>
    public List<string>? PresetWorkers;

    /// <summary>新会话预先选中的智能体（设置里智能体的「开新会话」）</summary>
    public string? PresetAgent;

    /// <summary>当前智能体的定义（默认 Limon 为 null）</summary>
    private JObj? AgentDef => S.Agent(agentId);

    /// <summary>智能体关了「操作电脑」时不显示 worker 行、不能从电脑选文件</summary>
    public bool ComputerAllowed => AgentDef?.ObjOrEmpty("capabilities").Bool("computer", true) ?? true;

    public bool MemoryAllowed => AgentDef?.ObjOrEmpty("capabilities").Bool("memory", true) ?? true;

    /// <summary>服务器配了搜索服务、且智能体没关「联网」能力时才显示联网搜索开关</summary>
    public bool WebSearchShown => S.Me.Bool("web_search_available", false) && (AgentDef?.ObjOrEmpty("capabilities").Bool("web", true) ?? true);

    public ChatPage(string? sessionId) { SessionId = sessionId; }

    public override string NavKey => SessionId == null ? "new" : "session:" + SessionId;

    public override UIElement? Title
    {
        get
        {
            var title = SessionId == null ? "新会话" : (session?.Str("title") is { Length: > 0 } t ? t : "新会话");
            var tb = K.Text(title, 15, bold: true);
            tb.MaxWidth = 520;
            var a = AgentDef;
            UIElement head = a == null ? tb : K.Row(8, K.Tip(AgentStyle.Badge(a.Str("icon"), a.Str("color"), 20), a.Str("name")), tb);
            if (SessionId == null || session == null) return head;
            var b = K.RowBtn(head, () => SessionActions.Rename(W, session), new Thickness(8, 4, 8, 4));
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
            var browser = K.IconBtn("globe", "浏览器", () => W.ToggleBrowser());
            if (SessionId == null || session == null) return K.Row(2, browser, settings);
            var more = K.IconBtn("more", "更多", null);
            more.Click += (_, _) =>
            {
                var m = new ContextMenu { PlacementTarget = more, Placement = PlacementMode.Bottom };
                m.Items.Add(K.Item("重命名", () => SessionActions.Rename(W, session!)));
                m.Items.Add(K.Item("删除会话", () => SessionActions.Delete(W, session!)));
                m.IsOpen = true;
            };
            return K.Row(2, browser, settings, more);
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
            if (PresetAgent != null && s.Agent(PresetAgent) is { } pa) ApplyAgent(pa);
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
        s.AgentsChanged += OnAgentsChanged;
        s.ModelsChanged += OnModelsChanged;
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
            s.AgentsChanged -= OnAgentsChanged;
            s.ModelsChanged -= OnModelsChanged;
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
        agentId = ss["agent_id"] as string;
        useMemory = ss.Bool("use_memory", true);
        contributeMemory = ss.Bool("contribute_memory", true);
        webSearch = ss.Bool("web_search", true);
        reasoningEffort = ss.Str("reasoning_effort");
        busy = ss.Str("status") is "running" or "waiting_confirm";
    }

    // ---------------- 对话区 ----------------

    /// <summary>
    /// 新会话空白页（docs/ui.md 6.1）：顶部智能体选择（默认 Limon + 我能用的），开场白与示例问题，「无痕」开关。
    /// </summary>
    private void ShowEmpty()
    {
        RefreshPlaceholder();
        var s = S;
        var a = AgentDef;
        var root = new StackPanel { HorizontalAlignment = HorizontalAlignment.Stretch, VerticalAlignment = VerticalAlignment.Center, MaxWidth = 560, Margin = new Thickness(16) };

        // 智能体：可换行的卡片
        if (s.Agents.Count > 0)
        {
            var wrap = new WrapPanel { HorizontalAlignment = HorizontalAlignment.Center, Margin = new Thickness(0, 0, 0, 22) };
            wrap.Children.Add(AgentCard(null));
            foreach (var ag in s.Agents) wrap.Children.Add(AgentCard(ag));
            root.Children.Add(wrap);
        }

        // 默认 Limon：开场白上方放大号柠檬宝宝；自定义智能体：它自己的图标色块
        FrameworkElement logo = a == null ? Mascot.Image(96) : AgentStyle.Badge(a.Str("icon"), a.Str("color"), 48);
        logo.HorizontalAlignment = HorizontalAlignment.Center;
        root.Children.Add(K.Margin(logo, 0, 0, 0, a == null ? 10 : 14));
        var greeting = a?.Str("greeting") is { Length: > 0 } g ? g : a == null ? "有什么可以帮你？" : a.Str("name");
        root.Children.Add(K.Margin(new TextBlock { Text = greeting, FontSize = a?.Str("greeting").Length > 0 ? 15 : 18, FontWeight = a?.Str("greeting").Length > 0 ? FontWeights.Normal : FontWeights.SemiBold, Foreground = Th.Text, HorizontalAlignment = HorizontalAlignment.Center, TextWrapping = TextWrapping.Wrap, TextAlignment = TextAlignment.Center, MaxWidth = 480 }, 0, 0, 0, 18));

        var examples = a?.Strs("examples") is { Count: > 0 } ex0 ? ex0
            : ComputerAllowed && workers.Count > 0 ? new List<string> { "看看这台电脑的磁盘空间", "截个屏告诉我屏幕上有什么", "整理下载文件夹" }
            : new List<string> { "帮我写一封请假邮件", "解释一下什么是向量数据库", "把这段话翻译成英文" };
        foreach (var ex in examples.Take(6))
        {
            var text = ex;
            var b = K.RowBtn(K.Bar(K.Icon("sparkles", 15, Th.Accent), K.Text(text, 14), K.Icon("arrowRight", 14, Th.Text3), 10), () =>
            {
                input.Text = text;
                input.CaretIndex = text.Length;
                input.Focus();
            }, new Thickness(14, 10, 14, 10));
            b.Background = Th.Bg2;
            b.Margin = new Thickness(0, 0, 0, 8);
            b.MaxWidth = 420;
            root.Children.Add(b);
        }

        // 无痕：这个会话不用、也不写记忆
        var incognito = K.Switch(!useMemory && !contributeMemory, on =>
        {
            useMemory = contributeMemory = !on;
        });
        incognito.IsEnabled = MemoryAllowed;
        var inc = K.Row(8, K.Icon("eyeOff", 15, Th.Text2), K.Text("无痕", 13, Th.Text2), K.Info("无痕会话不读取记忆，也不会写入记忆"), incognito);
        inc.HorizontalAlignment = HorizontalAlignment.Center;
        inc.Margin = new Thickness(0, 10, 0, 0);
        root.Children.Add(inc);
        chatArea.Child = K.Scroll(root);
        ((ScrollViewer)chatArea.Child).VerticalAlignment = VerticalAlignment.Center;
    }

    private FrameworkElement AgentCard(JObj? a)
    {
        var selected = (a?.Str("id")) == agentId;
        UIElement badge = a == null ? AgentStyle.MascotBadge(30) : AgentStyle.Badge(a.Str("icon"), a.Str("color"), 30);
        var name = K.Text(a == null ? "Limon" : a.Str("name"), 13, bold: true);
        var desc = K.Text(a == null ? "默认智能体" : a.Str("description"), 11.5, Th.Text2);
        var head = K.Row(4, name, a?.Str("scope") == "global" ? K.Chip("系统") : null);
        var card = K.RowBtn(K.Bar(badge, K.Col(1, head, desc), null, 8), () =>
        {
            if (a == null) ClearAgent();
            else ApplyAgent(a);
            ShowEmpty();
        }, new Thickness(10, 8, 10, 8));
        card.Width = 176;
        card.Margin = new Thickness(4);
        card.Background = selected ? Th.Selection : Th.Bg2;
        card.BorderBrush = selected ? Th.Accent : Brushes.Transparent;
        card.BorderThickness = new Thickness(1);
        K.Tip(card, a == null ? "Limon" : a.Str("description").Length > 0 ? a.Str("description") : a.Str("name"));
        return card;
    }

    /// <summary>新会话选了智能体：模型、worker、档位换成它的默认值（没设的沿用当前的）</summary>
    private void ApplyAgent(JObj a)
    {
        agentId = a.Str("id");
        if (a.Obj("model") is { } m && m.Str("model_id").Length > 0) model = Json.O("provider_id", m.Str("provider_id"), "model_id", m.Str("model_id"));
        reasoningEffort = Fmt.ClampEffort(reasoningEffort, Efforts);
        if (a["permission"] is string p && p.Length > 0) permission = p;
        var ws = a.Strs("workers").Where(S.Workers.ContainsKey).ToList();
        if (ws.Count > 0) workers = ws;
        if (!ComputerAllowed)
        {
            workers = new List<string>();
            refs.Clear();
        }
        if (!MemoryAllowed) useMemory = contributeMemory = false;
        mcpEnabled = -1;
        RefreshComposer();
        RefreshHeader();
    }

    private void ClearAgent()
    {
        agentId = null;
        var st = Settings.Shared;
        workers = st.LastWorkers.Where(S.Workers.ContainsKey).ToList();
        permission = st.LastPermission;
        useMemory = contributeMemory = true;
        webSearch = true;
        mcpEnabled = -1;
        RefreshComposer();
        RefreshHeader();
    }

    private void ShowChat()
    {
        chatArea.Child = Chat.Element;
        Chat.SetVisible(true);
        Chat.ClearPending();
        Chat.ApplyTheme();
        Chat.Call("clear");
        PushAssistant();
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
        PushAssistant();
        Chat.Call("setMessages", Json.A(all), hasMore);
        Chat.Call("setBusy", busy);
        Chat.Call("setPendingConfirm", session?.Obj("pending_confirm"));
    }

    /// <summary>回复者头像与名字（渲染器 setAssistant）：默认智能体是柠檬宝宝「Limon」，自定义智能体是它的名字与颜色。clear 不会重置，切换会话都要重推</summary>
    private void PushAssistant()
    {
        Chat.Call("setAssistant", AgentStyle.Assistant(AgentDef));
        RefreshPlaceholder();
    }

    /// <summary>取 before 之前最近的一页消息（按 seq 正序）</summary>
    private async Task<List<JObj>> FetchPage(string sid, long before)
    {
        var list = (await S.Api.GetList($"/api/sessions/{sid}/messages?before_seq={before}&limit={PageSize}")).Objs().ToList();
        list.Sort((x, y) => x.Long("seq").CompareTo(y.Long("seq")));
        return list;
    }

    /// <summary>「加载更早」：往前再翻一页</summary>
    private async Task LoadEarlier()
    {
        var sid = SessionId;
        if (sid == null || loadingMore || !hasMore || all.Count == 0) return;
        loadingMore = true;
        try
        {
            var first = all.Where(m => m.Long("seq") > 0).Select(m => m.Long("seq")).DefaultIfEmpty(0).Min();
            var part = await FetchPage(sid, first);
            if (SessionId != sid) return;
            var ids = new HashSet<string>(all.Select(m => m.Str("id")));
            part = part.Where(m => !ids.Contains(m.Str("id"))).ToList();
            hasMore = part.Count > 0 && part.Count >= PageSize;
            all.InsertRange(0, part);
            Chat.Call("prependMessages", Json.A(part), hasMore);
        }
        catch (ApiException e) { W.ShowToast(e.Message); }
        finally { loadingMore = false; }
    }

    /// <summary>重新取会话与最新一页消息（打开会话、解锁后、重连后）</summary>
    public void Reload()
    {
        var sid = SessionId;
        if (sid == null) return;
        Ui.Run(async () =>
        {
            try
            {
                var ss = await S.Api.Get($"/api/sessions/{sid}");
                var list = await FetchPage(sid, 1L << 50);
                if (SessionId != sid || W.Current != this) return;
                TakeSession(ss);
                S.UpsertSession(ss);
                all = list;
                hasMore = list.Count >= PageSize;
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
                else all.Add(m);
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

    /// <summary>模型列表到了（解锁后、重连后才取到时）：还没选模型就用第一个</summary>
    private void OnModelsChanged()
    {
        if (model == null || S.Model(model) == null && SessionId == null)
        {
            var last = Settings.Shared.LastModel;
            model = S.Model(last) != null ? last : S.Models.FirstOrDefault(m => m.Str("kind", "chat") == "chat") is { } m0 ? Ref(m0) : model;
        }
        RefreshComposer();
    }

    /// <summary>智能体列表到了（登录后异步取）：新会话页重画选择区，已有会话刷新顶栏徽标</summary>
    private void OnAgentsChanged()
    {
        if (SessionId == null)
        {
            if (PresetAgent != null && agentId == null && S.Agent(PresetAgent) is { } pa) ApplyAgent(pa);
            ShowEmpty();
        }
        else PushAssistant();
        RefreshHeader();
    }

    private void OnWorkersChanged()
    {
        if (SessionId != null) PushWorkers();
        else ShowEmpty();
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
            case "needMedia":
                SendMedia(m.Str("id"));
                break;
            case "saveImage":
                SaveImage(m.Str("name"), m.Str("data"));
                break;
            case "confirm":
                Ui.Run(async () =>
                {
                    // 有选项的卡片（如网站授权）带上选了哪个 choice（docs/worker-browser.md 3.3）
                    var body = Json.O("confirm_id", m.Str("id"), "approve", m.Bool("approve")).SetIf("choice", m.Str("choice"));
                    try { await s.Api.Post($"/api/sessions/{SessionId}/confirm", body); }
                    catch (ApiException e) { W.ShowToast(e.Message); }
                });
                break;
            case "secret":
                // 填写登录信息卡片（docs/worker-browser.md 3.4）：answer 原样提交；含密码，不写日志、不存盘
                if (m.Obj("answer") is not { } answer) break;
                Ui.Run(async () =>
                {
                    try { await s.Api.Post($"/api/sessions/{SessionId}/secret", answer); }
                    catch (ApiException e) { W.ShowToast(e.Message); }
                });
                break;
            case "retry":
                if (lastUserText != null) Ui.Run(() => SendRaw(lastUserText, lastUserAttachments));
                break;
            case "loadMore":
                Ui.Run(LoadEarlier);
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
            case "uiAnswer":
                AnswerUi(m);
                break;
        }
    }

    /// <summary>
    /// 交互组件作答（docs/ui-components.md）：value 原样转发给服务器。成功后不用做别的（组件消息的更新与生成的用户消息走事件流照常 upsert）；
    /// 失败时让渲染器把组件恢复可操作并显示原因
    /// </summary>
    private void AnswerUi(JObj m)
    {
        var sid = SessionId;
        var rawId = m.Str("id");
        if (UiAnswer.Parse(m) is not { } a)
        {
            Log.Error("交互组件作答参数不对：" + Json.Stringify(m));
            if (rawId.Length > 0) Chat.Call("uiAnswerFailed", rawId, "组件 ID 不对");
            return;
        }
        if (sid == null)
        {
            Chat.Call("uiAnswerFailed", a.id, "会话还没有建好");
            return;
        }
        Ui.Run(async () =>
        {
            try { await S.Api.Post(UiAnswer.Path(sid, a.id), UiAnswer.Body(a.value)); }
            catch (Exception e)
            {
                var reason = e is ApiException ae ? UiAnswer.FailReason(ae.Code, ae.Message) : UiAnswer.FailReason("network", "");
                Log.Error($"交互组件作答失败（{a.id}）：{e.Message}");
                if (SessionId == sid) Chat.Call("uiAnswerFailed", a.id, reason);
            }
        });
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

    /// <summary>
    /// 查看器要播放视频附件（docs/renderer.md needMedia）：整个下载后按 1 MB 原始数据一块依次 mediaChunk，最后一块 done=true；
    /// 不缓存。Call 都在界面线程上按顺序执行
    /// </summary>
    private void SendMedia(string id)
    {
        if (id.Length == 0) return;
        var api = S.Api;
        Ui.Run(async () =>
        {
            byte[] bytes;
            try { bytes = await api.Download($"/api/attachments/{id}"); }
            catch (Exception e)
            {
                Log.Error("下载视频失败：" + e.Message);
                Chat.Call("mediaFailed", id, e is ApiException a ? a.Message : "下载失败：" + e.Message);
                return;
            }
            const int chunk = 1024 * 1024;
            if (bytes.Length == 0)
            {
                Chat.Call("mediaChunk", id, "", true);
                return;
            }
            for (var off = 0; off < bytes.Length; off += chunk)
            {
                var n = Math.Min(chunk, bytes.Length - off);
                Chat.Call("mediaChunk", id, Convert.ToBase64String(bytes, off, n), off + n >= bytes.Length);
            }
        });
    }

    /// <summary>查看器里保存网页生成的图片（SVG、流程图转成的 PNG，docs/renderer.md saveImage）：弹保存对话框写入解码后的字节</summary>
    private void SaveImage(string name, string data)
    {
        byte[] bytes;
        try { bytes = Convert.FromBase64String(data); }
        catch (FormatException)
        {
            W.ShowToast("保存失败：图片数据不对");
            return;
        }
        var dlg = new Microsoft.Win32.SaveFileDialog { FileName = name.Length > 0 ? name : "image.png" };
        if (dlg.ShowDialog(W) != true) return;
        try
        {
            File.WriteAllBytes(dlg.FileName, bytes);
            W.ShowToast("已保存");
        }
        catch (Exception e) { W.ShowToast("保存失败：" + e.Message); }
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

        var plus = K.IconBtn("plus", "上传文件或从电脑选择", null, 19);
        plus.Click += (_, _) =>
        {
            var m = new ContextMenu { PlacementTarget = plus, Placement = PlacementMode.Top };
            m.Items.Add(K.Item("上传文件", PickFiles));
            var online = S.Workers.Values.Any(w => w.Bool("online"));
            m.Items.Add(K.Item("从电脑选择", PickFromWorker, enabled: ComputerAllowed && online));
            m.IsOpen = true;
        };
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

        var inputBox = K.WithPlaceholder(input, PlaceholderText);
        inputPlaceholder = inputBox.Children.OfType<TextBlock>().FirstOrDefault();
        var inputRow = K.Bar(plus, inputBox, sendBtn, 6);
        var toolsRow = K.Row(4, modelBtn, mcpBtn, permBtn);
        var box = new Border
        {
            Background = Th.Card, BorderBrush = Th.Sep, BorderThickness = new Thickness(1), CornerRadius = new CornerRadius(14),
            Padding = new Thickness(10, 8, 10, 6), Child = K.Col(4, attachRow, refsRow, deliverRow, inputRow, toolsRow),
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

    /// <summary>输入框提示跟着回复者：「给 Limon 发消息」或「给 &lt;智能体名字&gt; 发消息」</summary>
    private string PlaceholderText => "给 " + (AgentDef?.Str("name") is { Length: > 0 } n ? n : "Limon") + " 发消息";

    private TextBlock? inputPlaceholder;

    private void RefreshPlaceholder()
    {
        if (inputPlaceholder != null) inputPlaceholder.Text = PlaceholderText;
    }

    private void RefreshComposer()
    {
        RefreshPlaceholder();
        if (modelBtn == null) return;
        RefreshWorkers();
        K.RefreshDropdown(modelBtn);
        K.RefreshDropdown(permBtn);
        RefreshMcpButton();
        RefreshAttachments();
        RefreshRefs();
        RefreshSend();
    }

    private bool CanSend => (input.Text.Trim().Length > 0 || attachments.Count > 0 || refs.Count > 0) && attachments.All(a => !a.Uploading && a.Error == null) && model != null;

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
        var sendRefs = refs.Select(r => (object?)r).ToList();
        var deliver = ids.Count > 0 && deliverOn && deliverWorker != null && workers.Contains(deliverWorker) ? deliverWorker : null;
        input.Text = "";
        attachments.Clear();
        refs.Clear();
        RefreshAttachments();
        RefreshRefs();
        Ui.Run(() => SendRaw(text, ids, restoreOnError: true, sendRefs, deliver));
    }

    private async Task SendRaw(string text, List<string> ids, bool restoreOnError = false, List<object?>? sendRefs = null, string? deliver = null)
    {
        var s = S;
        try
        {
            if (SessionId == null)
            {
                // 新会话：先建会话，再发第一条
                var body = Json.O("model", model, "permission", permission, "workers", Json.A(workers), "disabled_mcp", Json.A(disabledMcp),
                    "use_memory", useMemory, "contribute_memory", contributeMemory, "web_search", webSearch);
                if (agentId != null) body["agent_id"] = agentId;
                if (reasoningEffort.Length > 0) body["reasoning_effort"] = reasoningEffort;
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
            var msg = Json.O("text", text, "attachments", Json.A(ids));
            if (sendRefs is { Count: > 0 }) msg["refs"] = new JArr(sendRefs);
            if (deliver != null) msg["deliver_worker"] = deliver;
            var m = await s.Api.Post($"/api/sessions/{SessionId}/messages", msg);
            lastUserText = text;
            lastUserAttachments = ids;
            if (m.Bool("queued")) queuedHint.Visibility = Visibility.Visible;
            if (!all.Any(x => x.Str("id") == m.Str("id")))
            {
                all.Add(m);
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
        workerRow.Visibility = ComputerAllowed ? Visibility.Visible : Visibility.Collapsed;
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
        RefreshDeliver();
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
        var efforts = Efforts;
        if (efforts.Count > 0)
        {
            m.Items.Add(new Separator());
            m.Items.Add(K.GroupHeader("思考等级"));
            foreach (var e in new[] { "" }.Concat(efforts))
            {
                var it = new MenuItem { Header = K.Text(Fmt.EffortLabel(e), 13), IsChecked = e == reasoningEffort };
                it.Click += (_, _) => { SetEffort(e); panel?.Refresh(); };
                m.Items.Add(it);
            }
        }
        return m;
    }

    /// <summary>当前模型可调的思考等级（空 = 不能调，不显示选项）</summary>
    public List<string> Efforts => Fmt.Efforts(S.Model(model));
    public string ReasoningEffort => reasoningEffort;

    /// <summary>选思考等级：新会话本地记住、建会话时带上；已有会话立即 PATCH（失败按会话原值恢复）</summary>
    public void SetEffort(string e)
    {
        reasoningEffort = e;
        if (SessionId != null) Patch(Json.O("reasoning_effort", e));
    }

    public void SetModel(JObj r)
    {
        model = r;
        K.RefreshDropdown(modelBtn);
        RefreshSend();
        if (SessionId == null)
        {
            Settings.Shared.LastModel = r;
            reasoningEffort = Fmt.ClampEffort(reasoningEffort, Efforts);
        }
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
            Filter = "全部文件|*.*|图片|*.png;*.jpg;*.jpeg;*.gif;*.webp;*.bmp",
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
            if (fi.Length > S.MaxUploadBytes)
            {
                Dialog.Info("文件太大", $"「{fi.Name}」有 {Fmt.Size(fi.Length)}，超过服务器允许的单个附件上限 {Fmt.Size(S.MaxUploadBytes)}。");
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
                var r = await S.Api.Upload(name, mime, data, (sent, total) =>
                {
                    a.Sent = sent;
                    if (a.Uploading) RefreshAttachments();
                });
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
            if (a.Uploading)
            {
                var pct = a.Size > 0 ? (int)Math.Min(100, a.Sent * 100 / a.Size) : 0;
                g.Children.Add(new Border
                {
                    Background = Th.Scrim, CornerRadius = new CornerRadius(8),
                    Child = new TextBlock { Text = pct + "%", Foreground = Brushes.White, FontSize = 12, FontWeight = FontWeights.SemiBold, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center },
                });
            }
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
        RefreshDeliver();
    }

    // ---------- 引用 worker 上的文件、附件转存 ----------

    private void PickFromWorker()
    {
        var picked = FileBrowser.Pick(W, S, workers);
        if (picked == null || picked.Count == 0) return;
        foreach (var r in picked)
        {
            if (refs.Any(x => x.Str("worker_id") == r.Str("worker_id") && x.Str("path") == r.Str("path"))) continue;
            refs.Add(r);
        }
        // 被引用的电脑加入会话引用（服务器发消息时也会自动加）
        var add = picked.Select(r => r.Str("worker_id")).Where(id => !workers.Contains(id)).Distinct().ToList();
        if (add.Count > 0) SetWorkers(workers.Concat(add).ToList());
        RefreshRefs();
        RefreshSend();
    }

    private void RefreshRefs()
    {
        refsRow.Children.Clear();
        refsRow.Visibility = refs.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
        foreach (var r in refs.ToList())
        {
            var rr = r;
            var path = r.Str("path");
            var x = K.IconBtn("close", "移除", () =>
            {
                refs.Remove(rr);
                RefreshRefs();
                RefreshSend();
            }, 11);
            x.Padding = new Thickness(2);
            var chip = new Border
            {
                Background = Th.Bg2, CornerRadius = new CornerRadius(8), Padding = new Thickness(8, 3, 4, 3), Margin = new Thickness(0, 0, 6, 4), MaxWidth = 360,
                Child = K.Bar(K.Row(5, K.Icon(r.Bool("is_dir") ? "folder" : "file", 13, Th.Text2), K.Text(S.WorkerName(r.Str("worker_id")), 12.5, Th.Text2)),
                    K.Tip(K.Text(path, 12.5), path), x, 5),
            };
            refsRow.Children.Add(chip);
        }
    }

    /// <summary>有附件、且会话引用了 worker 时：「同时存到 [电脑]」开关（docs/ui.md 6.2）</summary>
    private void RefreshDeliver()
    {
        var targets = workers.Where(S.Workers.ContainsKey).ToList();
        if (attachments.Count == 0 || targets.Count == 0 || !ComputerAllowed)
        {
            deliverRow.Content = null;
            return;
        }
        if (deliverWorker == null || !targets.Contains(deliverWorker)) deliverWorker = targets[0];
        var sw = K.Switch(deliverOn, on => deliverOn = on);
        UIElement target = targets.Count == 1
            ? K.Text(S.WorkerName(deliverWorker), 13)
            : K.Dropdown(() => K.Text(S.WorkerName(deliverWorker!), 13), () =>
            {
                var m = new ContextMenu();
                foreach (var id in targets) m.Items.Add(K.Item(S.WorkerName(id), () =>
                {
                    deliverWorker = id;
                    RefreshDeliver();
                }, id == deliverWorker));
                return m;
            });
        var row = K.Row(8, sw, K.Text("同时存到", 13, Th.Text2), target, K.Info("把这条消息的附件原样存到那台电脑的「下载\\Limon」文件夹"));
        row.Margin = new Thickness(2, 0, 0, 6);
        deliverRow.Content = row;
    }

    // ---------- 给会话设置面板用 ----------

    public List<string> Workers => workers;
    public bool UseMemory => useMemory;
    public bool ContributeMemory => contributeMemory;

    /// <summary>会话设置面板里的「使用记忆」「贡献记忆」</summary>
    public void SetMemory(bool use, bool contribute)
    {
        useMemory = use;
        contributeMemory = contribute;
        if (SessionId != null) Patch(Json.O("use_memory", use, "contribute_memory", contribute));
        else ShowEmpty();
    }
    public bool WebSearch => webSearch;

    /// <summary>会话设置面板里的「联网搜索」</summary>
    public void SetWebSearch(bool on)
    {
        webSearch = on;
        if (SessionId != null) Patch(Json.O("web_search", on));
    }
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
        if (!page.ComputerAllowed) col.Children.Add(K.Margin(K.Muted("这个智能体关闭了「操作电脑」能力", 13), 0, 6, 0, 0));
        else if (s.Workers.Count == 0) col.Children.Add(K.Margin(K.Muted("没有分配给你的 worker", 13), 0, 6, 0, 0));
        foreach (var w in page.ComputerAllowed ? s.Workers.Values.OrderByDescending(v => v.Bool("online")).ThenBy(v => v.Str("name")) : Enumerable.Empty<JObj>())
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

        var efforts = page.Efforts;
        if (efforts.Count > 0)
        {
            col.Children.Add(K.Margin(K.Text("思考等级", 13, Th.Text2, bold: true), 0, 18, 0, 6));
            foreach (var e in new[] { "" }.Concat(efforts))
            {
                col.Children.Add(new RadioButtonRow(Fmt.EffortLabel(e), null, page.ReasoningEffort == e, () =>
                {
                    page.SetEffort(e);
                    Refresh();
                }));
            }
        }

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

        if (page.WebSearchShown)
        {
            col.Children.Add(K.Margin(K.Text("联网", 13, Th.Text2, bold: true), 0, 18, 0, 6));
            var webSw = K.Switch(page.WebSearch, on => page.SetWebSearch(on));
            col.Children.Add(K.Margin(K.Bar(null, K.Row(6, K.Text("联网搜索", 13), K.Info("需要时上网搜索最新信息，回答会注明来源；关闭后你发来的网址仍可打开")), webSw), 0, 4, 0, 4));
        }

        col.Children.Add(K.Margin(K.Text("记忆", 13, Th.Text2, bold: true), 0, 18, 0, 6));
        var useSw = K.Switch(page.UseMemory, on => page.SetMemory(on, page.ContributeMemory));
        var contribSw = K.Switch(page.ContributeMemory, on => page.SetMemory(page.UseMemory, on));
        useSw.IsEnabled = contribSw.IsEnabled = page.MemoryAllowed;
        col.Children.Add(K.Margin(K.Bar(null, K.Row(6, K.Text("使用记忆", 13), K.Info("这个会话读取记忆索引、能用记忆工具")), useSw), 0, 4, 0, 4));
        col.Children.Add(K.Margin(K.Bar(null, K.Row(6, K.Text("贡献记忆", 13), K.Info("这个会话能写记忆，后台整理也会读它")), contribSw), 0, 4, 0, 4));
        if (!page.MemoryAllowed) col.Children.Add(K.Muted("这个智能体关闭了记忆能力", 12));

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
        public RadioButtonRow(string text, string? icon, bool on, Action click)
        {
            Style = Styles.Get("l.RowBtn");
            Padding = new Thickness(8, 6, 8, 6);
            Content = K.Bar(icon == null ? null : K.Icon(icon, 15, on ? Th.Accent : Th.Text2), K.Text(text, 13), on ? K.Icon("check", 14, Th.Accent) : null, 8);
            if (on) Background = Th.Selection;
            Click += (_, _) => click();
        }
    }
}
