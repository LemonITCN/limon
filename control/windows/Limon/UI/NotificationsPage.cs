using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;

namespace Limon;

/// <summary>通知（docs/ui.md 3.8）：图标、标题、正文、时间；未读加粗 + 左侧主色竖条；点进入对应会话并标为已读；「全部已读」。</summary>
internal sealed class NotificationsPage : Page
{
    private readonly StackPanel list = new();
    private readonly List<JObj> items = new();
    private bool hasMore, loading;

    public override string NavKey => "notifications";
    public override UIElement? Title => K.Text("通知", 15, bold: true);
    public override UIElement? Actions => K.Btn("全部已读", () => Ui.Run(ReadAll), "ghost", "check");

    public override FrameworkElement Build()
    {
        S.NotificationArrived += OnNew;
        Ui.Run(() => Load(false));
        var page = K.Page(list);
        if (page is ScrollViewer sv)
            sv.ScrollChanged += (_, e) =>
            {
                if (e.VerticalOffset > 0 && e.VerticalOffset + e.ViewportHeight >= e.ExtentHeight - 40 && hasMore && !loading) Ui.Run(() => Load(true));
            };
        return page;
    }

    public override void Closed() => W.State!.NotificationArrived -= OnNew;

    private void OnNew(JObj n)
    {
        items.Insert(0, n);
        Render();
    }

    private async Task Load(bool more)
    {
        loading = true;
        try
        {
            var path = "/api/notifications?limit=50";
            if (more && items.Count > 0) path += "&before=" + items.Last().Long("created_at");
            var r = await S.Api.Get(path);
            if (!more) items.Clear();
            var got = r.ArrOrEmpty("items").Objs().ToList();
            items.AddRange(got);
            hasMore = got.Count >= 50;
            S.SetUnread(r.Int("unread"));
            Render();
        }
        catch (ApiException e) { W.ShowToast(e.Message); }
        finally { loading = false; }
    }

    private async Task ReadAll()
    {
        try
        {
            await S.Api.Post("/api/notifications/read", Json.O("all", true));
            foreach (var n in items) n["read"] = true;
            S.SetUnread(0);
            Render();
        }
        catch (ApiException e) { W.ShowToast(e.Message); }
    }

    private void Render()
    {
        list.Children.Clear();
        if (items.Count == 0)
        {
            list.Children.Add(K.Empty("bell", "没有通知"));
            return;
        }
        var col = new StackPanel();
        foreach (var n in items)
        {
            if (col.Children.Count > 0) col.Children.Add(K.Sep());
            col.Children.Add(Row(n));
        }
        list.Children.Add(new Border { Background = Th.Card, BorderBrush = Th.Sep, BorderThickness = new Thickness(1), CornerRadius = new CornerRadius(12), Child = col, ClipToBounds = true });
    }

    private UIElement Row(JObj n)
    {
        var unread = !n.Bool("read");
        var kind = n.Str("kind");
        var color = kind switch { "task_failed" or "session_error" => Th.Danger, "confirm" => Th.Warning, "task_done" => Th.Success, _ => Th.Text2 };
        var title = K.Text(n.Str("title"), 14, bold: unread);
        var body = K.Text(n.Str("body"), 13, Th.Text2, wrap: true);
        body.MaxHeight = 40;
        var mid = K.Col(3, K.Bar(null, title, K.Text(Fmt.Time(n.Long("created_at")), 12, Th.Text3), 8), body);
        var content = K.Bar(K.Icon(Fmt.NotificationIcon(kind), 18, color), mid, null, 12);
        var g = new Grid();
        g.Children.Add(K.RowBtn(content, () => Ui.Run(() => Open(n)), new Thickness(16, 11, 14, 11)));
        if (unread) g.Children.Add(new Border { Width = 3, Background = Th.Accent, HorizontalAlignment = HorizontalAlignment.Left, IsHitTestVisible = false });
        return g;
    }

    private async Task Open(JObj n)
    {
        if (!n.Bool("read"))
        {
            try
            {
                await S.Api.Post("/api/notifications/read", Json.O("ids", Json.A(n.Str("id"))));
                n["read"] = true;
                S.SetUnread(S.Unread - 1);
            }
            catch (ApiException) { }
        }
        var sid = n.Str("session_id");
        if (sid.Length > 0) W.OpenSession(sid);
        else if (n.Str("task_id").Length > 0) W.Navigate(new TasksPage());
        else Render();
    }
}
