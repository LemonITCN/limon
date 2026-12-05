using System.IO;
using System.Text;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Media;

namespace Limon;

/// <summary>
/// 设置里的四个新栏目（docs/ui.md 6.3）：智能体、Skills、记忆、指令。每个是一个能放进设置页的视图。
/// </summary>
internal static class PersonalPages
{
    /// <summary>页内标题栏：左标题，右按钮</summary>
    private static FrameworkElement Head(string title, params UIElement?[] right)
    {
        var bar = K.Bar(null, K.Text(title, 13, Th.Text2, bold: true), K.Row(8, right), 8);
        bar.Margin = new Thickness(4, 0, 0, 8);
        return bar;
    }

    private static Border List(StackPanel rows) => new() { Background = Th.Card, BorderBrush = Th.Sep, BorderThickness = new Thickness(1), CornerRadius = new CornerRadius(12), Child = rows };

    private static void AddRow(StackPanel rows, UIElement row)
    {
        if (rows.Children.Count > 0) rows.Children.Add(K.Sep());
        rows.Children.Add(row);
    }

    // ================= 智能体 =================

    public static FrameworkElement Agents(MainWindow w)
    {
        var s = w.State!;
        var col = new StackPanel();
        void Render()
        {
            col.Children.Clear();
            col.Children.Add(Head("我的智能体", K.Btn("新建", () =>
            {
                if (AgentEditor.Edit(w, null)) Ui.Run(Reload);
            }, "primary", "plus")));
            var mine = s.Agents.Where(a => a.Bool("editable")).ToList();
            var sys = s.Agents.Where(a => !a.Bool("editable")).ToList();
            var rows = new StackPanel();
            if (mine.Count == 0) rows.Children.Add(K.Margin(Mascot.Inline("还没有自己的智能体"), 14, 12, 14, 12));
            foreach (var a in mine) AddRow(rows, Row(a));
            col.Children.Add(List(rows));
            if (sys.Count > 0)
            {
                col.Children.Add(K.Margin(Head("系统智能体"), 0, 22, 0, 0));
                var srows = new StackPanel();
                foreach (var a in sys) AddRow(srows, Row(a));
                col.Children.Add(List(srows));
            }
        }
        FrameworkElement Row(JObj a)
        {
            var id = a.Str("id");
            var editable = a.Bool("editable");
            var info = K.Col(2, K.Row(6, K.Text(a.Str("name"), 14, bold: true), editable ? null : K.Chip("系统")), a.Str("description").Length > 0 ? K.Muted(a.Str("description"), 12.5) : null);
            var start = K.Btn("开新会话", () => w.Navigate(new ChatPage(null) { PresetAgent = id }), "secondary", "messagePlus");
            var edit = editable ? K.IconBtn("pencil", "编辑", () =>
            {
                if (AgentEditor.Edit(w, a)) Ui.Run(Reload);
            }, 15) : null;
            var row = K.Bar(AgentStyle.Badge(a.Str("icon"), a.Str("color"), 34), info, K.Row(4, start, edit), 12);
            row.Margin = new Thickness(14, 10, 10, 10);
            return row;
        }
        async Task Reload()
        {
            await s.LoadAgents();
            Render();
        }
        Render();
        Ui.Run(Reload);
        return col;
    }

    // ================= Skills =================

    public static FrameworkElement Skills(MainWindow w)
    {
        var s = w.State!;
        var col = new StackPanel();
        List<JObj> list = new();
        async Task Reload()
        {
            try
            {
                list = (await s.Api.GetList("/api/skills")).Objs().ToList();
                Render();
            }
            catch (ApiException e) { w.ShowToast(e.Message); }
        }
        void Render()
        {
            col.Children.Clear();
            var import = K.Btn("导入 zip", () => Ui.Run(async () =>
            {
                var dlg = new Microsoft.Win32.OpenFileDialog { Filter = "Skill 压缩包|*.zip", Title = "导入 Skill（Claude Code 格式）" };
                if (dlg.ShowDialog(w) != true) return;
                try
                {
                    await s.Api.Bytes("POST", "/api/skills/import", File.ReadAllBytes(dlg.FileName), "application/zip");
                    w.ShowToast("已导入");
                    await Reload();
                }
                catch (ApiException e) { Dialog.Info("导入失败", e.Message); }
                catch (IOException e) { Dialog.Info("导入失败", e.Message); }
            }), "secondary", "upload");
            col.Children.Add(Head("我的 Skills", import, K.Btn("新建", () =>
            {
                if (SkillEditor.Edit(w, null)) Ui.Run(Reload);
            }, "primary", "plus")));
            var mine = list.Where(k => k.Bool("editable")).ToList();
            var sys = list.Where(k => !k.Bool("editable")).ToList();
            var rows = new StackPanel();
            if (mine.Count == 0) rows.Children.Add(K.Margin(Mascot.Inline("还没有自己的 Skill"), 14, 12, 14, 12));
            foreach (var k in mine) AddRow(rows, Row(k));
            col.Children.Add(List(rows));
            if (sys.Count > 0)
            {
                col.Children.Add(K.Margin(Head("系统 Skills"), 0, 22, 0, 0));
                var srows = new StackPanel();
                foreach (var k in sys) AddRow(srows, Row(k));
                col.Children.Add(List(srows));
            }
        }
        FrameworkElement Row(JObj k)
        {
            var id = k.Str("id");
            var title = k.Str("title") is { Length: > 0 } t ? t : k.Str("name");
            var files = k.ArrOrEmpty("files").Count;
            var info = K.Col(2, K.Row(6, K.Text(title, 14, bold: true), K.Text("/" + k.Str("name"), 12, Th.Text3), k.Bool("editable") ? null : K.Chip("系统"), files > 0 ? K.Chip($"{files} 个附件", icon: "paperclip") : null),
                k.Str("description").Length > 0 ? K.Muted(k.Str("description"), 12.5) : null);
            var sw = K.Switch(k.Bool("enabled", true), on => Ui.Run(async () =>
            {
                try { await s.Api.Put($"/api/skills/{id}/enabled", Json.O("enabled", on)); }
                catch (ApiException e) { w.ShowToast(e.Message); }
            }));
            K.Tip(sw, "启用");
            // 系统 Skill 服务器不让导出，只给自己的显示导出
            var export = !k.Bool("editable") ? null : K.IconBtn("download", "导出 zip", () => Ui.Run(async () =>
            {
                var dlg = new Microsoft.Win32.SaveFileDialog { FileName = k.Str("name") + ".zip", Filter = "zip|*.zip" };
                if (dlg.ShowDialog(w) != true) return;
                try
                {
                    File.WriteAllBytes(dlg.FileName, await s.Api.Bytes("GET", $"/api/skills/{id}/export"));
                    w.ShowToast("已导出");
                }
                catch (ApiException e) { Dialog.Info("导出失败", e.Message); }
                catch (IOException e) { Dialog.Info("导出失败", e.Message); }
            }), 15);
            var edit = K.IconBtn(k.Bool("editable") ? "pencil" : "eye", k.Bool("editable") ? "编辑" : "查看", () =>
            {
                if (SkillEditor.Edit(w, k)) Ui.Run(Reload);
            }, 15);
            var row = K.Bar(AgentStyle.Icon("book-open", 18, Th.Text2), info, K.Row(2, sw, export, edit), 12);
            row.Margin = new Thickness(14, 10, 10, 10);
            return row;
        }
        col.Children.Add(K.Spinner(16));
        Ui.Run(Reload);
        return col;
    }

    // ================= 记忆 =================

    public static readonly (string key, string label)[] MemoryTypes = { ("user", "关于我"), ("feedback", "做法与纠正"), ("project", "进行中的事"), ("reference", "资料位置") };

    public static string MemoryTypeLabel(string t) => MemoryTypes.FirstOrDefault(x => x.key == t).label ?? t;

    public static string MemorySourceLabel(string s) => s switch
    {
        "user" => "你让它记的",
        "model" => "模型记的",
        "background" => "后台整理",
        "manual" => "手动添加",
        _ => s,
    };

    public static FrameworkElement Memories(MainWindow w)
    {
        var s = w.State!;
        var col = new StackPanel();
        var settingsHost = new ContentControl();
        var listHost = new StackPanel();
        string type = "", owner = "", query = "";
        Button typeBtn = null!, ownerBtn = null!;
        var search = K.Input();
        search.Width = 200;
        var searchBox = K.WithPlaceholder(search, "搜索记忆");
        var debounce = 0;
        search.TextChanged += (_, _) =>
        {
            var my = ++debounce;
            Ui.After(350, () =>
            {
                if (my != debounce) return;
                query = search.Text.Trim();
                Ui.Run(Load);
            });
        };
        typeBtn = K.Dropdown(() => K.Text(type.Length == 0 ? "全部类型" : MemoryTypeLabel(type), 13), () =>
        {
            var m = new ContextMenu();
            m.Items.Add(K.Item("全部类型", () => { type = ""; Ui.Run(Load); }, type.Length == 0));
            foreach (var (k, l) in MemoryTypes) m.Items.Add(K.Item(l, () => { type = k; Ui.Run(Load); }, type == k));
            return m;
        });
        ownerBtn = K.Dropdown(() => K.Text(owner.Length == 0 ? "全部归属" : owner == "shared" ? "共享" : s.Agent(owner)?.Str("name") ?? "智能体", 13), () =>
        {
            var m = new ContextMenu();
            m.Items.Add(K.Item("全部归属", () => { owner = ""; Ui.Run(Load); }, owner.Length == 0));
            m.Items.Add(K.Item("共享", () => { owner = "shared"; Ui.Run(Load); }, owner == "shared"));
            foreach (var a in s.Agents)
            {
                var id = a.Str("id");
                m.Items.Add(K.Item(a.Str("name"), () => { owner = id; Ui.Run(Load); }, owner == id));
            }
            return m;
        });

        async Task LoadSettings()
        {
            try
            {
                var ms = await s.Api.Get("/api/me/memory-settings");
                var serverOn = ms.Bool("server_enabled", true);
                var serverBg = ms.Bool("server_background", true);
                async Task Put(bool auto, bool bg)
                {
                    try { await s.Api.Put("/api/me/memory-settings", Json.O("auto", auto, "background", bg)); }
                    catch (ApiException e) { w.ShowToast(e.Message); }
                    await LoadSettings();
                }
                var auto = K.Switch(ms.Bool("auto", true), on => Ui.Run(() => Put(on, ms.Bool("background", true))));
                var bg = K.Switch(ms.Bool("background", true), on => Ui.Run(() => Put(ms.Bool("auto", true), on)));
                auto.IsEnabled = serverOn;
                bg.IsEnabled = serverOn && serverBg;
                settingsHost.Content = K.Section("",
                    K.SettingRow("对话中自动记忆", auto, serverOn ? "模型在对话里主动记下你的偏好、纠正和以后还要用的决定" : "管理员关闭了记忆功能"),
                    K.SettingRow("后台整理", bg, serverOn && serverBg ? "会话闲置一段时间后，从对话里整理出值得记住的内容，并合并重复的记忆" : "管理员关闭了后台整理"));
            }
            catch (ApiException e) { settingsHost.Content = K.ErrorBar(e.Message); }
        }

        async Task Load()
        {
            K.RefreshDropdown(typeBtn);
            K.RefreshDropdown(ownerBtn);
            try
            {
                var q = new List<string>();
                if (query.Length > 0) q.Add("q=" + Uri.EscapeDataString(query));
                if (type.Length > 0) q.Add("type=" + type);
                if (owner.Length > 0) q.Add("agent_id=" + Uri.EscapeDataString(owner));
                var list = (await s.Api.GetList("/api/memories" + (q.Count > 0 ? "?" + string.Join("&", q) : ""))).Objs()
                    .OrderByDescending(m => m.Bool("pinned")).ThenByDescending(m => m.Long("updated_at")).ToList();
                listHost.Children.Clear();
                var rows = new StackPanel();
                if (list.Count == 0) rows.Children.Add(K.Margin(Mascot.Inline(query.Length > 0 || type.Length > 0 || owner.Length > 0 ? "没有符合条件的记忆" : "还没有记忆"), 14, 12, 14, 12));
                foreach (var m in list) AddRow(rows, Row(m));
                listHost.Children.Add(List(rows));
            }
            catch (ApiException e)
            {
                listHost.Children.Clear();
                listHost.Children.Add(K.ErrorBar(e.Message));
            }
        }

        FrameworkElement Row(JObj m)
        {
            var agent = s.Agent(m["agent_id"] as string);
            var head = K.Row(6, K.Chip(MemoryTypeLabel(m.Str("type"))), m.Bool("pinned") ? K.Tip(K.Icon("pin", 13, Th.Accent), "置顶") : null, K.Text(m.Str("title"), 14, bold: true));
            var body = K.Text(m.Str("content"), 12.5, Th.Text2, wrap: true);
            body.MaxHeight = 36;
            body.TextTrimming = TextTrimming.CharacterEllipsis;
            var meta = K.Muted($"{MemorySourceLabel(m.Str("source"))} · {(agent != null ? agent.Str("name") + "专用" : "共享")} · 更新于 {Fmt.Time(m.Long("updated_at"))}", 11.5);
            return K.RowBtn(K.Col(4, head, body, meta), () =>
            {
                if (MemoryEditor.Edit(w, m)) Ui.Run(Load);
            }, new Thickness(14, 10, 14, 10));
        }

        var add = K.Btn("新增", () =>
        {
            if (MemoryEditor.Edit(w, null)) Ui.Run(Load);
        }, "primary", "plus");
        var clear = K.Btn("清空全部记忆", () => Ui.Run(async () =>
        {
            if (!Dialog.Confirm("清空全部记忆", "删除你的全部记忆（包括置顶的），不能恢复。", "继续", danger: true)) return;
            if (!Dialog.Confirm("再确认一次", "真的要清空全部记忆吗？", "清空", danger: true)) return;
            try
            {
                await s.Api.Post("/api/memories/clear");
                await Load();
            }
            catch (ApiException e) { w.ShowToast(e.Message); }
        }), "danger", "trash");
        clear.HorizontalAlignment = HorizontalAlignment.Left;

        col.Children.Add(settingsHost);
        var filters = K.Bar(K.Row(8, typeBtn, ownerBtn), null, K.Row(8, searchBox, add), 8);
        filters.Margin = new Thickness(0, 18, 0, 10);
        col.Children.Add(filters);
        col.Children.Add(listHost);
        col.Children.Add(K.Margin(clear, 0, 18, 0, 0));
        Ui.Run(LoadSettings);
        Ui.Run(Load);
        return col;
    }

    // ================= 指令 =================

    public const int InstructionsLimit = 20 * 1024;

    public static FrameworkElement Instructions(MainWindow w)
    {
        var s = w.State!;
        var box = K.Input("", multiline: true, minLines: 14);
        box.FontFamily = Th.MonoFont;
        box.FontSize = 13;
        box.MaxHeight = 520;
        var count = K.Muted("", 12);
        var saveBtn = K.Btn("保存", () => { }, "primary");
        void Count()
        {
            var n = Encoding.UTF8.GetByteCount(box.Text);
            count.Text = $"{n:N0} / {InstructionsLimit:N0} 字节";
            count.Foreground = n > InstructionsLimit ? Th.Danger : Th.Text2;
            saveBtn.IsEnabled = n <= InstructionsLimit;
        }
        box.TextChanged += (_, _) => Count();
        saveBtn.Click += (_, _) => Ui.Run(async () =>
        {
            try
            {
                await s.Api.Put("/api/me/instructions", Json.O("instructions", box.Text));
                w.ShowToast("已保存");
            }
            catch (ApiException e) { w.ShowToast(e.Message); }
        });
        Ui.Run(async () =>
        {
            try { box.Text = (await s.Api.Get("/api/me/instructions")).Str("instructions"); }
            catch (ApiException e) { w.ShowToast(e.Message); }
        });
        Count();
        var head = K.Row(6, K.Text("个人指令", 13, Th.Text2, bold: true), K.Info("每次对话都会带上，模型不会改它。比如「回答尽量简短」「我在北京，用公制单位」"));
        var col = K.Col(10, head, K.WithPlaceholder(box, "写给 Limon 的长期要求"), K.Bar(null, count, saveBtn));
        return col;
    }

    // ================= 小工具 =================

    /// <summary>多选列表（MCP、Skills、worker）：返回面板，选中的 ID 写进 selected</summary>
    public static FrameworkElement MultiSelect(IEnumerable<(string id, string label)> items, HashSet<string> selected)
    {
        var wrap = new WrapPanel();
        var any = false;
        foreach (var (id, label) in items)
        {
            any = true;
            var c = new CheckBox { IsChecked = selected.Contains(id), Margin = new Thickness(0, 4, 16, 4), Content = K.Text(label, 13) };
            c.Click += (_, _) =>
            {
                if (c.IsChecked == true) selected.Add(id);
                else selected.Remove(id);
            };
            wrap.Children.Add(c);
        }
        if (!any) wrap.Children.Add(K.Muted("没有可选的项目", 12.5));
        return wrap;
    }

    /// <summary>「全部」或「指定」：全部时隐藏多选列表</summary>
    public static FrameworkElement AllOrPick(string allLabel, bool all, Action<bool> changed, FrameworkElement pick)
    {
        pick.Visibility = all ? Visibility.Collapsed : Visibility.Visible;
        var seg = K.Segmented(new[] { allLabel, "指定" }, all ? 0 : 1, i =>
        {
            pick.Visibility = i == 0 ? Visibility.Collapsed : Visibility.Visible;
            changed(i == 0);
        });
        return K.Col(8, seg, pick);
    }

    /// <summary>极简 Markdown 预览（标题、列表、代码块、段落），Skill 正文编辑时看效果用</summary>
    public static FrameworkElement MarkdownPreview(string md)
    {
        var col = new StackPanel();
        var code = false;
        var buf = new StringBuilder();
        foreach (var raw in md.Replace("\r", "").Split('\n'))
        {
            var l = raw;
            if (l.TrimStart().StartsWith("```", StringComparison.Ordinal))
            {
                if (code)
                {
                    var tb = new TextBlock { Text = buf.ToString().TrimEnd('\n'), FontFamily = Th.MonoFont, FontSize = 12.5, Foreground = Th.Text, TextWrapping = TextWrapping.Wrap };
                    col.Children.Add(new Border { Background = Th.Bg2, CornerRadius = new CornerRadius(8), Padding = new Thickness(10, 8, 10, 8), Margin = new Thickness(0, 4, 0, 8), Child = tb });
                    buf.Clear();
                }
                code = !code;
                continue;
            }
            if (code)
            {
                buf.Append(l).Append('\n');
                continue;
            }
            if (l.Trim().Length == 0) continue;
            var level = l.TakeWhile(c => c == '#').Count();
            if (level is > 0 and <= 6 && l.Length > level && l[level] == ' ')
            {
                col.Children.Add(K.Margin(K.Text(l.Substring(level + 1), level == 1 ? 18 : level == 2 ? 16 : 14.5, bold: true, wrap: true), 0, 8, 0, 4));
                continue;
            }
            var t = l.TrimStart();
            if (t.StartsWith("- ", StringComparison.Ordinal) || t.StartsWith("* ", StringComparison.Ordinal))
            {
                col.Children.Add(K.Margin(K.Bar(K.Text("•", 14, Th.Text2), K.Text(t.Substring(2).Replace("**", ""), 13.5, wrap: true), null, 6), 8, 1, 0, 1));
                continue;
            }
            col.Children.Add(K.Margin(K.Text(l.Replace("**", "").Replace("`", ""), 13.5, wrap: true), 0, 2, 0, 4));
        }
        return col;
    }

    /// <summary>附件路径里的每一段转义（/api/skills/{id}/files/{路径}）</summary>
    public static string EscapePath(string path) => string.Join("/", path.Replace('\\', '/').Split('/').Where(x => x.Length > 0).Select(Uri.EscapeDataString));
}

/// <summary>智能体编辑（docs/ui.md 6.3）</summary>
internal static class AgentEditor
{
    public static bool Edit(MainWindow w, JObj? a)
    {
        var s = w.State!;
        var name = K.Input(a?.Str("name") ?? "");
        var icon = a?.Str("icon") is { Length: > 0 } i0 && AgentStyle.Has(i0) ? i0 : "bot";
        var color = a?.Str("color") is { Length: > 0 } c0 ? c0 : "lemon";
        var desc = K.Input(a?.Str("description") ?? "");
        var prompt = K.Input(a?.Str("prompt") ?? "", multiline: true, minLines: 8);
        prompt.FontFamily = Th.MonoFont;
        prompt.FontSize = 13;
        prompt.MaxHeight = 320;
        var model = a?.Obj("model");
        string? permission = a?["permission"] as string;
        var caps = a?.ObjOrEmpty("capabilities") ?? new JObj();
        var capComputer = K.Switch(caps.Bool("computer", true));
        var capWeb = K.Switch(caps.Bool("web", true));
        var capDraw = K.Switch(caps.Bool("draw", true));
        var capMemory = K.Switch(caps.Bool("memory", true));
        var mcpAll = a?["mcp"] is not JArr;
        var mcpSel = new HashSet<string>(a?.Strs("mcp") ?? new List<string>());
        var skillsAll = a?["skills"] is not JArr;
        var skillSel = new HashSet<string>(a?.Strs("skills") ?? new List<string>());
        var workerSel = new HashSet<string>(a?.Strs("workers") ?? new List<string>());
        var greeting = K.Input(a?.Str("greeting") ?? "", multiline: true, minLines: 2);
        var examples = K.Input(string.Join("\n", a?.Strs("examples") ?? new List<string>()), multiline: true, minLines: 3);

        // 图标与颜色
        var preview = new ContentControl { Content = AgentStyle.Badge(icon, color, 44) };
        var iconGrid = new WrapPanel();
        var colorRow = new WrapPanel();
        void RenderPickers()
        {
            preview.Content = AgentStyle.Badge(icon, color, 44);
            iconGrid.Children.Clear();
            foreach (var n in AgentStyle.IconNames)
            {
                var nn = n;
                var b = K.IconBtn("plus", n, () =>
                {
                    icon = nn;
                    RenderPickers();
                });
                b.Content = AgentStyle.Icon(n, 18, n == icon ? Th.OnPrimary : Th.Text2);
                b.Background = n == icon ? AgentStyle.ColorBrush(color) : Brushes.Transparent;
                b.Width = b.Height = 34;
                b.Margin = new Thickness(0, 0, 4, 4);
                iconGrid.Children.Add(b);
            }
            colorRow.Children.Clear();
            foreach (var (cn, label, _) in AgentStyle.Colors)
            {
                var c = cn;
                var dot = new Border
                {
                    Width = 26, Height = 26, CornerRadius = new CornerRadius(13), Background = AgentStyle.ColorBrush(cn),
                    BorderBrush = cn == color ? Th.Text : Brushes.Transparent, BorderThickness = new Thickness(2),
                };
                var b = K.IconBtn("plus", label, () =>
                {
                    color = c;
                    RenderPickers();
                });
                b.Content = dot;
                b.Padding = new Thickness(3);
                colorRow.Children.Add(b);
            }
        }
        RenderPickers();

        var modelBtn = K.Dropdown(() => K.Text(model == null ? "沿用上次" : s.Model(model)?.Str("name") ?? model.Str("model_id"), 13), () =>
        {
            var m = new ContextMenu();
            m.Items.Add(K.Item("沿用上次", () => model = null, model == null));
            foreach (var g in s.Models.GroupBy(x => x.Str("provider_name")))
            {
                m.Items.Add(K.GroupHeader(g.Key));
                foreach (var x in g)
                {
                    var r = Json.O("provider_id", x.Str("provider_id"), "model_id", x.Str("model_id"));
                    m.Items.Add(K.Item(x.Str("name"), () => model = r, Json.DeepEquals(r, model)));
                }
            }
            return m;
        }, 220);
        modelBtn.HorizontalAlignment = HorizontalAlignment.Left;
        var perms = new[] { "", "full", "confirm", "readonly" };
        var permCtl = K.Segmented(new[] { "沿用上次", "完全信任", "危险操作需确认", "只读" }, Math.Max(0, Array.IndexOf(perms, permission ?? "")), i => permission = i == 0 ? null : perms[i]);

        var mcpPick = new ContentControl { Content = K.Spinner(14) };
        var skillPick = new ContentControl { Content = K.Spinner(14) };
        Ui.Run(async () =>
        {
            try
            {
                var list = (await s.Api.GetList("/api/mcp")).Objs().Select(m => (m.Str("id"), m.Str("name")));
                mcpPick.Content = PersonalPages.MultiSelect(list, mcpSel);
            }
            catch (ApiException e) { mcpPick.Content = K.Muted(e.Message, 12); }
            try
            {
                var list = (await s.Api.GetList("/api/skills")).Objs().Select(k => (k.Str("id"), k.Str("title") is { Length: > 0 } t ? t : k.Str("name")));
                skillPick.Content = PersonalPages.MultiSelect(list, skillSel);
            }
            catch (ApiException e) { skillPick.Content = K.Muted(e.Message, 12); }
        });
        var workerPick = PersonalPages.MultiSelect(s.Workers.Values.OrderBy(x => x.Str("name")).Select(x => (x.Str("id"), x.Str("name"))), workerSel);

        FrameworkElement CapRow(string label, CheckBox sw, string info) => K.Margin(K.Bar(null, K.Row(6, K.Text(label, 13.5), K.Info(info)), sw), 0, 3, 0, 3);

        var form = K.Col(14,
            K.Bar(preview, K.Field("名字", name), null, 12),
            K.Field("图标", iconGrid),
            K.Field("颜色", colorRow),
            K.Field("简介", K.WithPlaceholder(desc, "一句话说明它做什么")),
            K.Field("提示词", prompt, "拼在系统提示里，最长 32 KB"),
            K.Field("默认模型", modelBtn),
            K.Field("默认档位", permCtl),
            K.Field("能力", K.Col(0,
                CapRow("操作电脑", capComputer, "worker 工具与 worker 上的 MCP；关闭后新会话不显示 worker 行"),
                CapRow("联网", capWeb, "抓取网页"),
                CapRow("画图", capDraw, "生成图片"),
                CapRow("记忆", capMemory, "读写记忆；关闭后这个智能体的会话都不用记忆"))),
            K.Field("MCP", PersonalPages.AllOrPick("我能用的全部", mcpAll, v => mcpAll = v, mcpPick)),
            K.Field("Skills", PersonalPages.AllOrPick("我启用的全部", skillsAll, v => skillsAll = v, skillPick)),
            K.Field("默认引用的 worker", workerPick),
            K.Field("开场白", greeting),
            K.Field("示例问题（每行一个，最多 6 条）", examples));
        var scroll = new ScrollViewer { Content = form, MaxHeight = 600, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, Padding = new Thickness(0, 0, 10, 0) };
        var d = new Dialog(a == null ? "新建智能体" : "编辑智能体", scroll, 640);
        var saved = false;
        if (a != null)
            d.AddButton("删除", "danger", async () =>
            {
                if (!Dialog.Confirm("删除智能体", $"删除「{a.Str("name")}」？已有的会话照常可用。", "删除", danger: true, owner: d)) return false;
                await s.Api.Delete($"/api/agents/{a.Str("id")}");
                saved = true;
                return true;
            });
        d.AddButton("取消", "secondary");
        d.AddButton("保存", "primary", async () =>
        {
            if (name.Text.Trim().Length == 0) throw new Exception("请填写名字");
            var ex = examples.Text.Split('\n').Select(x => x.Trim()).Where(x => x.Length > 0).ToList();
            if (ex.Count > 6) throw new Exception("示例问题最多 6 条");
            var body = Json.O("name", name.Text.Trim(), "icon", icon, "color", color, "description", desc.Text.Trim(), "prompt", prompt.Text,
                "model", model, "permission", permission,
                "capabilities", Json.O("computer", capComputer.IsChecked == true, "web", capWeb.IsChecked == true, "draw", capDraw.IsChecked == true, "memory", capMemory.IsChecked == true),
                "mcp", mcpAll ? null : Json.A(mcpSel), "skills", skillsAll ? null : Json.A(skillSel), "workers", Json.A(workerSel),
                "greeting", greeting.Text.Trim(), "examples", Json.A(ex), "all_users", true, "users", new JArr());
            if (a == null) await s.Api.Post("/api/agents", body);
            else await s.Api.Put($"/api/agents/{a.Str("id")}", body);
            saved = true;
            return true;
        }, true);
        d.ShowDialog();
        if (saved) Ui.Run(s.LoadAgents);
        return saved;
    }
}

/// <summary>Skill 编辑（新建 / 编辑；系统 Skill 只读），附件上传、下载、删除</summary>
internal static class SkillEditor
{
    public static bool Edit(MainWindow w, JObj? k)
    {
        var s = w.State!;
        var editable = k == null || k.Bool("editable");
        var id = k?.Str("id");
        var name = K.Input(k?.Str("name") ?? "");
        var title = K.Input(k?.Str("title") ?? "");
        var desc = K.Input(k?.Str("description") ?? "", multiline: true, minLines: 2);
        var body = K.Input(k?.Str("body") ?? "", multiline: true, minLines: 12);
        body.FontFamily = Th.MonoFont;
        body.FontSize = 13;
        body.MaxHeight = 360;
        foreach (var t in new[] { name, title, desc, body }) t.IsReadOnly = !editable;
        var previewHost = new Border { Visibility = Visibility.Collapsed, BorderBrush = Th.Sep, BorderThickness = new Thickness(1), CornerRadius = new CornerRadius(10), Padding = new Thickness(14), MaxHeight = 360 };
        var bodyTabs = K.Segmented(new[] { "编辑", "预览" }, 0, i =>
        {
            if (i == 1) previewHost.Child = new ScrollViewer { Content = PersonalPages.MarkdownPreview(body.Text), VerticalScrollBarVisibility = ScrollBarVisibility.Auto };
            previewHost.Visibility = i == 1 ? Visibility.Visible : Visibility.Collapsed;
            body.Visibility = i == 1 ? Visibility.Collapsed : Visibility.Visible;
        });

        var files = new StackPanel();
        var changed = false;
        async Task LoadFiles()
        {
            files.Children.Clear();
            if (id == null)
            {
                files.Children.Add(K.Muted("保存后可以添加附件", 12.5));
                return;
            }
            var all = (await s.Api.GetList("/api/skills")).Objs().FirstOrDefault(x => x.Str("id") == id);
            var list = all?.ArrOrEmpty("files").Objs().ToList() ?? new List<JObj>();
            if (list.Count == 0) files.Children.Add(K.Muted("没有附件", 12.5));
            foreach (var f in list)
            {
                var path = f.Str("path");
                var dl = K.IconBtn("download", "下载", () => Ui.Run(async () =>
                {
                    var dlg = new Microsoft.Win32.SaveFileDialog { FileName = IOPath.GetFileName(path) };
                    if (dlg.ShowDialog(w) != true) return;
                    try { File.WriteAllBytes(dlg.FileName, await s.Api.Bytes("GET", $"/api/skills/{id}/files/{PersonalPages.EscapePath(path)}")); }
                    catch (Exception e) { Dialog.Info("下载失败", e.Message); }
                }), 14);
                var del = editable ? K.IconBtn("trash", "删除", () => Ui.Run(async () =>
                {
                    if (!Dialog.Confirm("删除附件", $"删除「{path}」？", "删除", danger: true)) return;
                    try
                    {
                        await s.Api.Bytes("DELETE", $"/api/skills/{id}/files/{PersonalPages.EscapePath(path)}");
                        changed = true;
                        await LoadFiles();
                    }
                    catch (ApiException e) { Dialog.Info("删除失败", e.Message); }
                }), 14) : null;
                files.Children.Add(K.Bar(K.Icon("paperclip", 14, Th.Text2), K.Text(path, 13), K.Row(4, K.Muted(Fmt.Size(f.Long("size")), 12), dl, del), 8));
            }
            if (editable)
            {
                var up = K.Btn("上传附件", () => Ui.Run(async () =>
                {
                    var dlg = new Microsoft.Win32.OpenFileDialog { Multiselect = true, Title = "上传 Skill 附件" };
                    if (dlg.ShowDialog(w) != true) return;
                    foreach (var fn in dlg.FileNames)
                    {
                        try
                        {
                            var fi = new FileInfo(fn);
                            if (fi.Length > 5 << 20) throw new Exception($"「{fi.Name}」超过 5 MB");
                            await s.Api.Bytes("PUT", $"/api/skills/{id}/files/{PersonalPages.EscapePath(fi.Name)}", File.ReadAllBytes(fn));
                            changed = true;
                        }
                        catch (Exception e) { Dialog.Info("上传失败", e.Message); }
                    }
                    await LoadFiles();
                }), "secondary", "upload");
                up.HorizontalAlignment = HorizontalAlignment.Left;
                up.Margin = new Thickness(0, 6, 0, 0);
                files.Children.Add(up);
            }
        }
        Ui.Run(async () =>
        {
            try { await LoadFiles(); }
            catch (ApiException e) { files.Children.Add(K.Muted(e.Message, 12)); }
        });

        var form = K.Col(14,
            K.Field("名字", K.WithPlaceholder(name, "小写字母、数字与 -，也是 /名字 的调用名")),
            K.Field("显示名", title),
            K.Field("描述", desc, "写清做什么、什么时候用，模型靠它判断要不要用"),
            K.Field("正文", K.Col(8, bodyTabs, body, previewHost)),
            K.Field("附件", files, "单个最大 5 MB，合计最多 20 MB"));
        var scroll = new ScrollViewer { Content = form, MaxHeight = 620, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, Padding = new Thickness(0, 0, 10, 0) };
        var d = new Dialog(k == null ? "新建 Skill" : editable ? "编辑 Skill" : "查看 Skill", scroll, 680);
        var saved = false;
        if (k != null && editable)
            d.AddButton("删除", "danger", async () =>
            {
                if (!Dialog.Confirm("删除 Skill", $"删除「{k.Str("name")}」及其附件？", "删除", danger: true, owner: d)) return false;
                await s.Api.Delete($"/api/skills/{id}");
                saved = true;
                return true;
            });
        d.AddButton(editable ? "取消" : "关闭", "secondary");
        if (editable)
            d.AddButton(k == null ? "保存并继续" : "保存", "primary", async () =>
            {
                var n = name.Text.Trim();
                if (n.Length == 0 || n.Length > 64 || !n.All(c => c is >= 'a' and <= 'z' || c is >= '0' and <= '9' || c == '-')) throw new Exception("名字只能用小写字母、数字与 -，最长 64");
                var b = Json.O("name", n, "title", title.Text.Trim(), "description", desc.Text.Trim(), "body", body.Text, "all_users", true, "users", new JArr());
                if (id == null)
                {
                    var r = await s.Api.Post("/api/skills", b);
                    id = r.Str("id");
                    saved = true;
                    // 新建后留在对话框里加附件
                    await LoadFiles();
                    d.Title = "编辑 Skill";
                    w.ShowToast("已保存，可以添加附件");
                    return false;
                }
                await s.Api.Put($"/api/skills/{id}", b);
                saved = true;
                return true;
            }, true);
        d.ShowDialog();
        return saved || changed;
    }
}

/// <summary>记忆编辑：类型、标题、正文、置顶、归属；删除</summary>
internal static class MemoryEditor
{
    public static bool Edit(MainWindow w, JObj? m)
    {
        var s = w.State!;
        var types = PersonalPages.MemoryTypes.Select(t => t.key).ToArray();
        var type = m?.Str("type", "user") ?? "user";
        var title = K.Input(m?.Str("title") ?? "");
        var content = K.Input(m?.Str("content") ?? "", multiline: true, minLines: 6);
        content.MaxHeight = 300;
        var pinned = K.Switch(m?.Bool("pinned") ?? false);
        string? agent = m?["agent_id"] as string;
        var ownerBtn = K.Dropdown(() => K.Text(string.IsNullOrEmpty(agent) ? "共享（所有智能体）" : s.Agent(agent)?.Str("name") ?? "智能体", 13), () =>
        {
            var menu = new ContextMenu();
            menu.Items.Add(K.Item("共享（所有智能体）", () => agent = null, string.IsNullOrEmpty(agent)));
            foreach (var a in s.Agents)
            {
                var id = a.Str("id");
                menu.Items.Add(K.Item(a.Str("name"), () => agent = id, agent == id));
            }
            return menu;
        }, 220);
        ownerBtn.HorizontalAlignment = HorizontalAlignment.Left;
        var meta = m == null ? null : K.Muted($"{PersonalPages.MemorySourceLabel(m.Str("source"))} · 创建 {Fmt.DateTimeText(m.Long("created_at"))} · 更新 {Fmt.DateTimeText(m.Long("updated_at"))}" +
            (m.Long("last_used_at") > 0 ? " · 最近读取 " + Fmt.DateTimeText(m.Long("last_used_at")) : ""), 12, wrap: true);
        var form = K.Col(14,
            K.Field("类型", K.Segmented(PersonalPages.MemoryTypes.Select(t => t.label).ToList(), Math.Max(0, Array.IndexOf(types, type)), i => type = types[i])),
            K.Field("标题", title),
            K.Field("正文", content, "最长 4 KB"),
            K.Field("归属", ownerBtn),
            K.Bar(null, K.Row(6, K.Text("置顶", 13.5), K.Info("置顶的记忆排在索引最前，后台整理不会删")), pinned),
            meta);
        var d = new Dialog(m == null ? "新增记忆" : "编辑记忆", form, 560);
        var saved = false;
        if (m != null)
            d.AddButton("删除", "danger", async () =>
            {
                if (!Dialog.Confirm("删除记忆", $"删除「{m.Str("title")}」？", "删除", danger: true, owner: d)) return false;
                await s.Api.Delete($"/api/memories/{m.Str("id")}");
                saved = true;
                return true;
            });
        d.AddButton("取消", "secondary");
        d.AddButton("保存", "primary", async () =>
        {
            if (title.Text.Trim().Length == 0) throw new Exception("请填写标题");
            if (Encoding.UTF8.GetByteCount(content.Text) > 4096) throw new Exception("正文最长 4 KB");
            if (m == null)
                await s.Api.Post("/api/memories", Json.O("type", type, "title", title.Text.Trim(), "content", content.Text, "agent_id", string.IsNullOrEmpty(agent) ? null : agent, "pinned", pinned.IsChecked == true));
            else
                await s.Api.Put($"/api/memories/{m.Str("id")}", Json.O("type", type, "title", title.Text.Trim(), "content", content.Text, "pinned", pinned.IsChecked == true, "agent_id", agent ?? ""));
            saved = true;
            return true;
        }, true);
        d.ShowDialog();
        return saved;
    }
}
