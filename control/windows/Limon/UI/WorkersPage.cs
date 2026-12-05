using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;

namespace Limon;

/// <summary>Worker 列表（docs/ui.md 3.3）</summary>
internal sealed class WorkersPage : Page
{
    private readonly StackPanel list = new();

    public override string NavKey => "workers";
    public override UIElement? Title => K.Text("Worker", 15, bold: true);
    public override UIElement? Actions => K.IconBtn("refresh", "刷新", () => Ui.Run(Load));

    public override FrameworkElement Build()
    {
        S.WorkersChanged += Render;
        Render();
        Ui.Run(Load);
        return K.Page(list);
    }

    public override void Closed() => W.State!.WorkersChanged -= Render;

    private async Task Load()
    {
        try { await S.LoadWorkers(); }
        catch (ApiException e) { W.ShowToast(e.Message); }
    }

    private void Render()
    {
        list.Children.Clear();
        var ws = S.Workers.Values.OrderByDescending(w => w.Bool("online")).ThenBy(w => w.Str("name")).ToList();
        if (ws.Count == 0)
        {
            list.Children.Add(K.Empty("laptop", "还没有分配给你的 worker。请管理员在后台添加 worker 并分配给你。"));
            return;
        }
        var col = new StackPanel();
        foreach (var w in ws)
        {
            if (col.Children.Count > 0) col.Children.Add(K.Margin(K.Sep(), 52, 0, 0, 0));
            col.Children.Add(Row(w));
        }
        list.Children.Add(new Border { Background = Th.Card, BorderBrush = Th.Sep, BorderThickness = new Thickness(1), CornerRadius = new CornerRadius(12), Child = col, Padding = new Thickness(4) });
    }

    private Button Row(JObj w)
    {
        var online = w.Bool("online");
        var icon = new Border { Width = 36, Height = 36, CornerRadius = new CornerRadius(10), Background = Th.Bg2, Child = K.Icon(Fmt.OsIcon(w.Str("os")), 18, Th.Text2) };
        var status = K.Row(6, K.Dot(online ? Th.Success : Th.Text3, 7), K.Text(online ? "在线" : "离线 · " + Fmt.LastSeen(w.Long("last_seen")), 12.5, Th.Text2));
        var sub = K.Muted($"{Fmt.OsName(w.Str("os"))} · {w.Str("hostname")}", 12);
        var mid = K.Col(3, K.Bar(null, K.Text(w.Str("name"), 14.5, bold: true), status, 8), K.Bar(null, sub, K.Chip($"MCP {w.Int("mcp_count")}", icon: "plug"), 8));
        var id = w.Str("id");
        return K.RowBtn(K.Bar(icon, mid, K.Icon("chevronRight", 16, Th.Text3), 12), () => W.Navigate(new WorkerDetailPage(id)), new Thickness(12, 10, 12, 10));
    }
}

/// <summary>Worker 详情（docs/ui.md 3.4）：信息、「用它开新会话」、这台 worker 的 MCP（增删改、启用开关）</summary>
internal sealed class WorkerDetailPage : Page
{
    private readonly string id;
    private readonly StackPanel col = new();
    private readonly StackPanel mcpList = new();

    public WorkerDetailPage(string id) { this.id = id; }

    public override string NavKey => "workers";

    public override UIElement? Title => K.Row(4, K.IconBtn("chevronLeft", "返回", () => W.Navigate(new WorkersPage())), K.Text(S.WorkerName(id), 15, bold: true));

    public override FrameworkElement Build()
    {
        S.WorkersChanged += RenderInfo;
        RenderInfo();
        Ui.Run(LoadMcp);
        return K.Page(col);
    }

    public override void Closed() => W.State!.WorkersChanged -= RenderInfo;

    private void RenderInfo()
    {
        col.Children.Clear();
        if (!S.Workers.TryGetValue(id, out var w))
        {
            col.Children.Add(K.Empty("laptop", "这台 worker 已不再分配给你"));
            return;
        }
        var online = w.Bool("online");
        var newBtn = K.Btn("用它开新会话", () => W.Navigate(new ChatPage(null) { PresetWorkers = new List<string> { id } }), "primary", "messagePlus");
        newBtn.HorizontalAlignment = HorizontalAlignment.Left;
        col.Children.Add(newBtn);
        col.Children.Add(K.Margin(K.Section("信息",
            K.SettingRow("名字", K.Text(w.Str("name"))),
            K.SettingRow("状态", K.Row(6, K.Dot(online ? Th.Success : Th.Text3, 7), K.Text(online ? "在线" : "离线 · 最后在线 " + Fmt.LastSeen(w.Long("last_seen")), 13.5, Th.Text2))),
            K.SettingRow("主机名", K.Text(w.Str("hostname"), 13.5, Th.Text2)),
            K.SettingRow("系统 / 架构", K.Text($"{Fmt.OsName(w.Str("os"))} / {w.Str("arch")}", 13.5, Th.Text2)),
            K.SettingRow("版本", K.Text(w.Str("version") + (w.Str("update_version") is { Length: > 0 } u && u != w.Str("version") ? $"（可升级到 {u}）" : ""), 13.5, Th.Text2)),
            K.SettingRow("图形界面", K.Text(w.Bool("has_gui") ? "有" : "没有（不能截屏和操作鼠标键盘）", 13.5, Th.Text2)),
            K.SettingRow("权限上限", K.Text(Fmt.PermissionLabel(w.Str("max_permission")), 13.5, Th.Text2), "管理员设的上限与这台电脑本机设的上限取更严的一个；会话的档位不会高于它")), 0, 18, 0, 0));
        var add = K.Btn("添加", () => Edit(null), "secondary", "plus");
        var head = K.Bar(null, K.Text("MCP 服务器", 13, Th.Text2, bold: true), add);
        head.Margin = new Thickness(4, 22, 0, 8);
        col.Children.Add(head);
        col.Children.Add(mcpList);
    }

    private async Task LoadMcp()
    {
        mcpList.Children.Clear();
        mcpList.Children.Add(K.Spinner(16));
        try
        {
            var list = (await S.Api.GetList($"/api/workers/{id}/mcp")).Objs().ToList();
            McpViews.RenderList(mcpList, list, editable: true, Edit, m => Ui.Run(() => Delete(m)), (m, on) => Ui.Run(() => Toggle(m, on)));
        }
        catch (ApiException e)
        {
            mcpList.Children.Clear();
            mcpList.Children.Add(K.ErrorBar(e.Message));
        }
    }

    private void Edit(JObj? m)
    {
        if (McpViews.Edit(m, httpOnly: false, allowTrusted: true, async body =>
            {
                if (m == null) await S.Api.Post($"/api/workers/{id}/mcp", body);
                else await S.Api.Put($"/api/workers/{id}/mcp/{m.Str("id")}", body);
            })) Ui.Run(LoadMcp);
    }

    private async Task Delete(JObj m)
    {
        if (!Dialog.Confirm("删除 MCP", $"删除「{m.Str("name")}」？", "删除", danger: true)) return;
        try
        {
            await S.Api.Delete($"/api/workers/{id}/mcp/{m.Str("id")}");
            await LoadMcp();
        }
        catch (ApiException e) { W.ShowToast(e.Message); }
    }

    private async Task Toggle(JObj m, bool on)
    {
        var body = McpViews.InputOf(m);
        body["enabled"] = on;
        try
        {
            await S.Api.Put($"/api/workers/{id}/mcp/{m.Str("id")}", body);
            await LoadMcp();
        }
        catch (ApiException e)
        {
            W.ShowToast(e.Message);
            await LoadMcp();
        }
    }
}
