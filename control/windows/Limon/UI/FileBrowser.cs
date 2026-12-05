using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;

namespace Limon;

/// <summary>
/// worker 文件浏览器（docs/ui.md 6.2）：先选电脑（只列在线的，会话已引用的在前）→ 首页列驱动器（主目录在最前）→ 逐级进入；
/// 文件夹在前，显示名字、大小、修改时间；可多选文件与文件夹，也可「选择当前文件夹」。返回 refs：[{worker_id, path, is_dir}]。
/// </summary>
internal sealed class FileBrowser : Window
{
    private readonly AppState s;
    private readonly List<string> sessionWorkers;
    private readonly Dictionary<string, JObj> picked = new();
    private readonly ContentControl body = new();
    private readonly TextBlock status = K.Muted("", 12.5);
    private readonly Button ok;
    private string? worker;
    private JObj? listing;
    private List<JObj>? result;
    private int loadSeq;

    public static List<JObj>? Pick(Window owner, AppState s, List<string> sessionWorkers)
    {
        var w = new FileBrowser(s, sessionWorkers) { Owner = owner };
        w.ShowDialog();
        return w.result;
    }

    private FileBrowser(AppState s, List<string> sessionWorkers)
    {
        this.s = s;
        this.sessionWorkers = sessionWorkers;
        Title = "从电脑选择";
        Width = 720;
        Height = 560;
        MinWidth = 480;
        MinHeight = 360;
        WindowStartupLocation = WindowStartupLocation.CenterOwner;
        ShowInTaskbar = false;
        Th.Setup(this);
        if (AppIcon.Image is { } ic) Icon = ic;
        ok = K.Btn("确定", Done, "primary");
        ok.MinWidth = 76;
        var cancel = K.Btn("取消", Close);
        cancel.MinWidth = 76;
        var footer = K.Bar(null, status, K.Row(8, cancel, ok), 8);
        footer.Margin = new Thickness(16, 10, 16, 14);
        Content = K.Stack(null, body, new Border { Child = footer, BorderBrush = Th.Sep, BorderThickness = new Thickness(0, 1, 0, 0) });
        KeyDown += (_, e) =>
        {
            if (e.Key == System.Windows.Input.Key.Escape) Close();
        };
        var online = s.Workers.Values.Where(w => w.Bool("online")).ToList();
        if (online.Count == 1) Open(online[0].Str("id"), "");
        else ShowWorkers();
        UpdateStatus();
    }

    private void UpdateStatus()
    {
        status.Text = picked.Count == 0 ? "勾选文件或文件夹" : $"已选 {picked.Count} 项";
        ok.IsEnabled = picked.Count > 0;
    }

    private void Done()
    {
        result = picked.Values.ToList();
        Close();
    }

    private void ShowWorkers()
    {
        worker = null;
        listing = null;
        var col = new StackPanel { Margin = new Thickness(16, 14, 16, 8) };
        col.Children.Add(K.Margin(K.Title("选择电脑", 15), 4, 0, 0, 10));
        var list = s.Workers.Values.Where(w => w.Bool("online"))
            .OrderByDescending(w => sessionWorkers.Contains(w.Str("id"))).ThenBy(w => w.Str("name")).ToList();
        if (list.Count == 0) col.Children.Add(Mascot.Empty("没有在线的 worker", null, 56));
        foreach (var w in list)
        {
            var id = w.Str("id");
            var row = K.RowBtn(K.Bar(K.Icon(Fmt.OsIcon(w.Str("os")), 18, Th.Text2),
                K.Col(2, K.Text(w.Str("name"), 14), K.Muted($"{Fmt.OsName(w.Str("os"))} · {w.Str("hostname")}", 12)),
                K.Row(6, sessionWorkers.Contains(id) ? K.Chip("已引用") : null, K.Icon("chevronRight", 15, Th.Text3)), 12), () => Open(id, ""), new Thickness(12, 9, 12, 9));
            col.Children.Add(row);
        }
        body.Content = K.Scroll(col);
    }

    private void Open(string workerId, string path)
    {
        worker = workerId;
        var seq = ++loadSeq;
        body.Content = K.Empty("hourglass", "正在读取…");
        Ui.Run(async () =>
        {
            try
            {
                var l = await s.Api.Get($"/api/workers/{workerId}/fs?path={Uri.EscapeDataString(path)}");
                if (seq != loadSeq) return;
                listing = l;
                Render();
            }
            catch (ApiException e)
            {
                if (seq != loadSeq) return;
                body.Content = K.Stack(Header(path, null), K.Empty("alertCircle", e.Message, K.Btn("重试", () => Open(workerId, path))), null);
            }
        });
    }

    private static string Key(string worker, string path) => worker + "\n" + path;

    private FrameworkElement Header(string path, string? parent)
    {
        var back = K.IconBtn("chevronLeft", path.Length == 0 ? "选择电脑" : "返回上级", () =>
        {
            if (path.Length == 0) ShowWorkers();
            else Open(worker!, parent ?? "");
        }, 17);
        var pc = K.Link(s.WorkerName(worker!), () => Open(worker!, ""), 13.5);
        var crumbs = K.Row(6, pc, path.Length > 0 ? K.Text("›", 13.5, Th.Text3) : null, path.Length > 0 ? K.Tip(K.Text(path, 13.5), path) : null);
        UIElement? right = null;
        if (path.Length > 0)
        {
            var k = Key(worker!, path);
            var sel = K.Btn(picked.ContainsKey(k) ? "已选当前文件夹" : "选择当前文件夹", () =>
            {
                if (!picked.Remove(k)) picked[k] = Json.O("worker_id", worker, "path", path, "is_dir", true);
                UpdateStatus();
                Render();
            }, picked.ContainsKey(k) ? "primary" : "secondary", "folder");
            right = sel;
        }
        var bar = K.Bar(back, crumbs, right, 6);
        bar.Margin = new Thickness(10, 10, 14, 8);
        return new Border { Child = bar, BorderBrush = Th.Sep, BorderThickness = new Thickness(0, 0, 0, 1) };
    }

    private void Render()
    {
        if (listing == null || worker == null) return;
        var path = listing.Str("path");
        var parent = listing["parent"] as string;
        var entries = listing.ArrOrEmpty("entries").Objs().ToList();
        if (path.Length == 0)
        {
            // 驱动器页：主目录在最前
            var home = listing.Str("home");
            entries = entries.OrderByDescending(e => e.Str("path") == home).ToList();
            if (home.Length > 0 && !entries.Any(e => e.Str("path") == home)) entries.Insert(0, Json.O("name", "主目录", "path", home, "is_dir", true));
        }
        else entries = entries.OrderByDescending(e => e.Bool("is_dir")).ThenBy(e => e.Str("name"), StringComparer.OrdinalIgnoreCase).ToList();
        var col = new StackPanel { Margin = new Thickness(8, 4, 8, 8) };
        if (entries.Count == 0) col.Children.Add(K.Margin(K.Muted("空文件夹", 13), 12, 12, 0, 0));
        foreach (var e in entries.Take(2000)) col.Children.Add(Row(e, path.Length == 0, listing.Str("home")));
        if (listing.Bool("truncated")) col.Children.Add(K.Margin(K.Muted("这个文件夹内容太多，只显示了一部分", 12), 12, 8, 0, 0));
        body.Content = K.Stack(Header(path, parent), K.Scroll(col), null);
    }

    private FrameworkElement Row(JObj e, bool drives, string home)
    {
        var p = e.Str("path");
        var isDir = e.Bool("is_dir") || e.Bool("is_drive");
        var k = Key(worker!, p);
        var check = new CheckBox { IsChecked = picked.ContainsKey(k), VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(4, 0, 6, 0) };
        check.Click += (_, _) =>
        {
            if (check.IsChecked == true) picked[k] = Json.O("worker_id", worker, "path", p, "is_dir", isDir);
            else picked.Remove(k);
            UpdateStatus();
        };
        var icon = drives ? (p == home ? "home" : "archive") : isDir ? "folder" : "file";
        var name = drives && p == home ? "主目录" : e.Str("name") is { Length: > 0 } n ? n : p;
        var meta = isDir ? (e.Long("modified") > 0 ? Fmt.DateTimeText(e.Long("modified")) : "") : Fmt.Size(e.Long("size")) + (e.Long("modified") > 0 ? " · " + Fmt.DateTimeText(e.Long("modified")) : "");
        var content = K.Bar(K.Icon(icon, 17, isDir ? Th.Accent : Th.Text2), K.Text(name, 13.5), K.Row(8, K.Text(meta, 12, Th.Text3), isDir ? K.Icon("chevronRight", 14, Th.Text3) : null), 10);
        var btn = K.RowBtn(content, () =>
        {
            if (isDir) Open(worker!, p);
            else
            {
                check.IsChecked = check.IsChecked != true;
                if (check.IsChecked == true) picked[k] = Json.O("worker_id", worker, "path", p, "is_dir", false);
                else picked.Remove(k);
                UpdateStatus();
            }
        }, new Thickness(6, 6, 10, 6));
        K.Tip(btn, p);
        return K.Bar(check, btn, null, 0);
    }
}
