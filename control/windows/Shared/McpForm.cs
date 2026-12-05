using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;

namespace Limon;

/// <summary>MCP 列表行与编辑表单（worker 的 MCP、设置里「我的」MCP 共用）</summary>
internal static class McpViews
{
    public static Brush StateBrush(string s) => s switch
    {
        "connected" => Th.Success,
        "connecting" => Th.Warning,
        "error" => Th.Danger,
        _ => Th.Text3,
    };

    /// <summary>列表：名字、传输方式、状态点、工具数；失败时显示错误原文</summary>
    /// <summary>服务器返回的 McpServer：状态在 status 里（state、error、tools 数组）</summary>
    public static (string state, string error, int tools) ServerStatus(JObj m)
    {
        var st = m.ObjOrEmpty("status");
        return (st.Str("state"), st.Str("error"), st.ArrOrEmpty("tools").Count);
    }

    public static string StateLabel(string s) => s switch
    {
        "connected" => "已连接",
        "connecting" => "连接中",
        "error" => "出错",
        "disabled" => "已停用",
        "offline" => "离线",
        _ => s.Length > 0 ? s : "未运行",
    };

    public static void RenderList(StackPanel host, List<JObj> list, bool editable, Action<JObj>? edit, Action<JObj>? delete, Action<JObj, bool>? toggle,
        Func<JObj, (string state, string error, int tools)>? status = null)
    {
        status ??= ServerStatus;
        host.Children.Clear();
        if (list.Count == 0)
        {
            host.Children.Add(K.Margin(Mascot.Inline("还没有 MCP 服务器"), 4, 0, 0, 0));
            return;
        }
        var col = new StackPanel();
        foreach (var m in list)
        {
            if (col.Children.Count > 0) col.Children.Add(K.Sep());
            var (state, error, tools) = status(m);
            var head = K.Row(8, K.Dot(StateBrush(state), 8), K.Text(m.Str("name"), 14, bold: true), K.Chip(m.Str("transport") == "http" ? "HTTP" : "stdio"),
                m.Bool("trusted") ? K.Chip("信任") : null);
            var sub = K.Muted(StateLabel(state) + " · " + tools + " 个工具 · " + (m.Str("transport") == "http" ? m.Str("url") : (m.Str("command") + " " + string.Join(" ", m.Strs("args"))).Trim()), 12);
            var left = K.Col(4, head, sub, state == "error" && error.Length > 0 ? K.Margin(K.Selectable(error, 12), 0, 2, 0, 0) : null);
            if (state == "error" && left.Children[left.Children.Count - 1] is TextBox eb) eb.Foreground = Th.Danger;
            UIElement? right = null;
            if (editable)
            {
                var mm = m;
                var sw = K.Switch(m.Bool("enabled", true), on => toggle?.Invoke(mm, on));
                K.Tip(sw, "启用");
                right = K.Row(2, sw, K.IconBtn("pencil", "编辑", () => edit?.Invoke(mm), 15), K.IconBtn("trash", "删除", () => delete?.Invoke(mm), 15));
            }
            var row = K.Bar(null, left, right, 10);
            row.Margin = new Thickness(14, 10, 10, 10);
            col.Children.Add(row);
        }
        host.Children.Add(new Border { Background = Th.Card, BorderBrush = Th.Sep, BorderThickness = new Thickness(1), CornerRadius = new CornerRadius(12), Child = col });
    }

    /// <summary>从 McpServer 取出可回写的 McpServerInput（遮蔽形式的值原样回写，服务器保持原值）</summary>
    public static JObj InputOf(JObj m) => Json.O(
        "name", m.Str("name"), "enabled", m.Bool("enabled", true), "trusted", m.Bool("trusted"), "transport", m.Str("transport", "stdio"),
        "command", m.Str("command"), "args", m.ArrOrEmpty("args"), "env", m.ArrOrEmpty("env"), "cwd", m.Str("cwd"),
        "url", m.Str("url"), "headers", m.ArrOrEmpty("headers"));

    /// <summary>编辑表单（名字、传输、stdio：命令 / 参数 / 环境变量 / 工作目录；HTTP：URL / 请求头；信任开关）。保存成功返回 true。</summary>
    public static bool Edit(JObj? m, bool httpOnly, bool allowTrusted, Func<JObj, Task> save)
    {
        var name = K.Input(m?.Str("name") ?? "");
        var transport = httpOnly ? "http" : m?.Str("transport", "stdio") ?? "stdio";
        var command = K.Input(m?.Str("command") ?? "");
        var args = K.Input(string.Join("\n", m?.Strs("args") ?? new List<string>()), multiline: true, minLines: 3);
        var env = new KvEditor(m?.ArrOrEmpty("env"), "变量名", "值");
        var cwd = K.Input(m?.Str("cwd") ?? "");
        var url = K.Input(m?.Str("url") ?? "");
        var headers = new KvEditor(m?.ArrOrEmpty("headers"), "请求头", "值");
        var trusted = K.Switch(m?.Bool("trusted") ?? false);
        var stdioBox = K.Col(12, K.Field("命令", K.WithPlaceholder(command, "npx")), K.Field("参数（每行一个）", args), K.Field("环境变量", env), K.Field("工作目录", K.WithPlaceholder(cwd, "留空为默认")));
        var httpBox = K.Col(12, K.Field("URL", K.WithPlaceholder(url, "https://")), K.Field("请求头", headers));
        void Show()
        {
            stdioBox.Visibility = transport == "stdio" ? Visibility.Visible : Visibility.Collapsed;
            httpBox.Visibility = transport == "http" ? Visibility.Visible : Visibility.Collapsed;
        }
        Show();
        var col = K.Col(12, K.Field("名字", name));
        if (!httpOnly)
            col.Children.Add(K.Margin(K.Field("传输方式", K.Segmented(new[] { "stdio", "HTTP" }, transport == "http" ? 1 : 0, i =>
            {
                transport = i == 1 ? "http" : "stdio";
                Show();
            })), 0, 12, 0, 0));
        col.Children.Add(K.Margin(stdioBox, 0, 12, 0, 0));
        col.Children.Add(K.Margin(httpBox, 0, 12, 0, 0));
        if (allowTrusted) col.Children.Add(K.Margin(K.Bar(null, K.Row(6, K.Text("信任，不用确认"), K.Info("「危险操作需确认」档下调用这个 MCP 的工具不弹确认")), trusted, 8), 0, 14, 0, 0));
        var scroll = new ScrollViewer { Content = col, MaxHeight = 520, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, Padding = new Thickness(0, 0, 8, 0) };
        var d = new Dialog(m == null ? "添加 MCP 服务器" : "编辑 MCP 服务器", scroll, 500);
        var saved = false;
        d.AddButton("取消", "secondary");
        d.AddButton("保存", "primary", async () =>
        {
            if (name.Text.Trim().Length == 0) throw new Exception("请填写名字");
            if (transport == "stdio" && command.Text.Trim().Length == 0) throw new Exception("请填写命令");
            if (transport == "http" && !url.Text.Trim().StartsWith("http", StringComparison.OrdinalIgnoreCase)) throw new Exception("请填写 http:// 或 https:// 开头的 URL");
            var body = Json.O("name", name.Text.Trim(), "enabled", m?.Bool("enabled", true) ?? true, "trusted", allowTrusted && trusted.IsChecked == true, "transport", transport,
                "command", transport == "stdio" ? command.Text.Trim() : "",
                "args", transport == "stdio" ? Json.A(args.Text.Split('\n').Select(x => x.TrimEnd('\r')).Where(x => x.Trim().Length > 0)) : new JArr(),
                "env", transport == "stdio" ? env.Value : new JArr(), "cwd", transport == "stdio" ? cwd.Text.Trim() : "",
                "url", transport == "http" ? url.Text.Trim() : "", "headers", transport == "http" ? headers.Value : new JArr());
            await save(body);
            saved = true;
            return true;
        }, true);
        d.ShowDialog();
        return saved;
    }
}

/// <summary>键值对列表编辑（环境变量、请求头）</summary>
internal sealed class KvEditor : StackPanel
{
    private readonly List<(TextBox k, TextBox v)> rows = new();
    private readonly StackPanel list = new();
    private readonly string kHint, vHint;

    public KvEditor(JArr? init, string kHint, string vHint)
    {
        this.kHint = kHint;
        this.vHint = vHint;
        Children.Add(list);
        foreach (var o in init?.Objs() ?? Enumerable.Empty<JObj>()) Add(o.Str("key"), o.Str("value"));
        var add = K.Btn("添加一项", () => Add("", ""), "ghost", "plus");
        add.HorizontalAlignment = HorizontalAlignment.Left;
        add.Padding = new Thickness(6, 3, 8, 3);
        Children.Add(add);
    }

    private void Add(string k, string v)
    {
        var kb = K.Input(k);
        var vb = K.Input(v);
        kb.FontFamily = vb.FontFamily = Th.MonoFont;
        kb.FontSize = vb.FontSize = 13;
        var g = new Grid { Margin = new Thickness(0, 0, 0, 6) };
        g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(2, GridUnitType.Star) });
        g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(3, GridUnitType.Star) });
        g.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        var kp = K.WithPlaceholder(kb, kHint);
        var vp = K.WithPlaceholder(vb, vHint);
        vp.Margin = new Thickness(6, 0, 0, 0);
        Grid.SetColumn(vp, 1);
        var entry = (kb, vb);
        var del = K.IconBtn("close", "删除", () =>
        {
            rows.Remove(entry);
            list.Children.Remove(g);
        }, 14);
        Grid.SetColumn(del, 2);
        g.Children.Add(kp);
        g.Children.Add(vp);
        g.Children.Add(del);
        rows.Add(entry);
        list.Children.Add(g);
    }

    public JArr Value => Json.A(rows.Where(r => r.k.Text.Trim().Length > 0).Select(r => Json.O("key", r.k.Text.Trim(), "value", r.v.Text)));
}
