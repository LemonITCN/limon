using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;

namespace Limon;

/// <summary>
/// 左侧边栏（docs/ui.md 2）：顶部「新会话」；中间会话列表（置顶在前，按时间分组），右键置顶 / 重命名 / 删除，滚到底加载更多；
/// 底部 Worker、定时任务、通知（角标）、设置。
/// </summary>
internal sealed class Sidebar : Border
{
    private readonly MainWindow w;
    private readonly StackPanel list = new();
    private readonly ScrollViewer scroll;
    private readonly Dictionary<string, Button> navButtons = new();
    private readonly Border badge = K.Badge(0);
    private string highlight = "";
    private bool loadingMore;

    public Sidebar(MainWindow w)
    {
        this.w = w;
        var s = w.State!;
        var newBtn = K.Btn("新会话", w.NewSession, "primary", "messagePlus");
        newBtn.HorizontalAlignment = HorizontalAlignment.Stretch;
        newBtn.Padding = new Thickness(12, 8, 12, 8);
        K.Tip(newBtn, "新会话（Ctrl+N）");
        var top = new Border { Child = newBtn, Padding = new Thickness(12, 12, 12, 8) };

        scroll = K.Scroll(list);
        list.Margin = new Thickness(6, 0, 6, 8);
        scroll.ScrollChanged += (_, e) =>
        {
            if (e.VerticalOffset > 0 && e.VerticalOffset + e.ViewportHeight >= e.ExtentHeight - 40 && s.SessionsHasMore && !loadingMore)
            {
                loadingMore = true;
                Ui.Run(async () =>
                {
                    try { await s.LoadSessions(more: true); }
                    catch (ApiException) { }
                    finally { loadingMore = false; }
                });
            }
        };

        var bottom = new StackPanel { Margin = new Thickness(6, 6, 6, 10) };
        bottom.Children.Add(Nav("workers", "laptop", "Worker", () => w.Navigate(new WorkersPage())));
        bottom.Children.Add(Nav("tasks", "calendarClock", "定时任务", () => w.Navigate(new TasksPage())));
        bottom.Children.Add(Nav("notifications", "bell", "通知", () => w.Navigate(new NotificationsPage()), badge));
        bottom.Children.Add(Nav("settings", "gear", "设置", () => w.Navigate(new SettingsPage())));
        var bottomBox = new Border { Child = bottom, BorderBrush = Th.Sep, BorderThickness = new Thickness(0, 1, 0, 0) };

        Child = K.Stack(top, scroll, bottomBox);
        s.SessionsChanged += Render;
        s.WorkersChanged += Render;
        s.AgentsChanged += Render;
        Render();
        SetUnread(s.Unread);
    }

    private Button Nav(string key, string icon, string text, Action click, UIElement? extra = null)
    {
        var b = K.RowBtn(K.Bar(K.Icon(icon, 17, Th.Text2), K.Text(text), extra, 10), click, new Thickness(10, 7, 10, 7));
        navButtons[key] = b;
        return b;
    }

    public void SetUnread(int n)
    {
        ((TextBlock)badge.Child).Text = n > 99 ? "99+" : n.ToString();
        badge.Visibility = n > 0 ? Visibility.Visible : Visibility.Collapsed;
    }

    public void Highlight(string key)
    {
        highlight = key;
        foreach (var kv in navButtons) kv.Value.Background = kv.Key == key ? Th.Selection : Brushes.Transparent;
        Render();
    }

    private void Render()
    {
        var s = w.State;
        if (s == null) return;
        list.Children.Clear();
        if (s.Sessions.Count == 0)
        {
            list.Children.Add(K.Margin(Mascot.Empty("还没有会话，点上面的「新会话」开始", null, 56), 0, 24, 0, 0));
            return;
        }
        string? group = null;
        foreach (var ss in s.Sessions)
        {
            var g = ss.Bool("pinned") ? "置顶" : Fmt.Group(ss.Long("updated_at"));
            if (g != group)
            {
                group = g;
                list.Children.Add(K.Margin(K.Text(g, 12, Th.Text3, bold: true), 10, list.Children.Count == 0 ? 2 : 12, 0, 4));
            }
            list.Children.Add(Row(ss));
        }
        if (s.SessionsHasMore) list.Children.Add(K.Margin(K.Muted("滚动加载更多", 12), 10, 8, 0, 0));
    }

    private Button Row(JObj ss)
    {
        var s = w.State!;
        var id = ss.Str("id");
        var title = K.Text(ss.Str("title") is { Length: > 0 } t ? t : "新会话", 14);
        var status = ss.Str("status");
        UIElement? mark = status switch
        {
            "running" => K.Spinner(12),
            "waiting_confirm" => K.Dot(Th.Warning, 8),
            "error" => K.Dot(Th.Danger, 8),
            _ => null,
        };
        // 徽标：自定义智能体用它的色块，默认智能体（没有 agent_id）用柠檬宝宝；定时任务建的会话后面再跟一个时钟
        var agentId = ss["agent_id"] as string;
        var agent = s.Agent(agentId);
        UIElement? lead = agent != null ? K.Tip(AgentStyle.Badge(agent.Str("icon"), agent.Str("color"), 16), agent.Str("name"))
            : string.IsNullOrEmpty(agentId) ? AgentStyle.MascotBadge(16) : null;
        if (ss.Str("source") == "task")
        {
            var clock = K.Tip(K.Icon("clock", 13, Th.Text2), "定时任务");
            lead = lead == null ? clock : K.Row(4, lead, clock);
        }
        var head = K.Bar(lead, title, K.Row(6, mark, K.Text(Fmt.Time(ss.Long("updated_at")), 12, Th.Text3)), 6);

        // 预览：引用的 worker（最多 2 个，多的 +n）+ 最后一条
        var preview = new StackPanel { Orientation = Orientation.Horizontal };
        var workers = ss.Strs("workers");
        foreach (var wid in workers.Take(2))
        {
            var online = s.Workers.TryGetValue(wid, out var wi) && wi.Bool("online");
            preview.Children.Add(K.Margin(K.Chip(Fmt.Abbrev(s.WorkerName(wid)), null, online ? Th.Text2 : Th.Text3, "laptop"), 0, 0, 4, 0));
        }
        if (workers.Count > 2) preview.Children.Add(K.Margin(K.Text("+" + (workers.Count - 2), 12, Th.Text3), 0, 0, 4, 0));
        var pv = K.Text(ss.Str("last_message_preview").Replace('\n', ' '), 12.5, Th.Text2);
        var previewRow = K.Bar(preview.Children.Count > 0 ? preview : null, pv, null, 2);
        var body = K.Col(3, head, previewRow);
        var b = K.RowBtn(body, () => w.OpenSession(id), new Thickness(10, 7, 10, 7));
        b.Margin = new Thickness(0, 1, 0, 1);
        if (highlight == "session:" + id) b.Background = Th.Selection;
        b.ContextMenu = Menu(ss);
        return b;
    }

    private ContextMenu Menu(JObj ss)
    {
        var s = w.State!;
        var id = ss.Str("id");
        var pinned = ss.Bool("pinned");
        var m = new ContextMenu();
        m.Items.Add(K.Item(pinned ? "取消置顶" : "置顶", () => Ui.Run(async () =>
        {
            try { s.UpsertSession(await s.Api.Patch($"/api/sessions/{id}", Json.O("pinned", !pinned))); }
            catch (ApiException e) { w.ShowToast(e.Message); }
        })));
        m.Items.Add(K.Item("重命名", () => SessionActions.Rename(w, ss)));
        m.Items.Add(new Separator());
        m.Items.Add(K.Item("删除", () => SessionActions.Delete(w, ss)));
        return m;
    }
}

/// <summary>会话的重命名、删除（侧边栏右键与会话页「...」菜单共用）</summary>
internal static class SessionActions
{
    public static void Rename(MainWindow w, JObj ss)
    {
        var s = w.State!;
        var id = ss.Str("id");
        Dialog.Prompt("重命名会话", "", ss.Str("title"), "保存", async v =>
        {
            if (v.Length == 0) return "标题不能为空";
            try
            {
                s.UpsertSession(await s.Api.Patch($"/api/sessions/{id}", Json.O("title", v)));
                return null;
            }
            catch (ApiException e) { return e.Message; }
        });
    }

    public static void Delete(MainWindow w, JObj ss)
    {
        var s = w.State!;
        var id = ss.Str("id");
        var title = ss.Str("title") is { Length: > 0 } t ? t : "新会话";
        if (!Dialog.Confirm("删除会话", $"删除「{title}」？会话里的消息和图片会一起删除，不能恢复。", "删除", danger: true)) return;
        Ui.Run(async () =>
        {
            try
            {
                await s.Api.Delete($"/api/sessions/{id}");
                s.RemoveSession(id);
                if (w.Current is ChatPage cp && cp.SessionId == id) w.NewSession();
            }
            catch (ApiException e) { w.ShowToast(e.Message); }
        });
    }
}
