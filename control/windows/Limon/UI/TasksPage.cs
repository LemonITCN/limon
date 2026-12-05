using System.Globalization;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;

namespace Limon;

/// <summary>定时任务列表（docs/ui.md 3.7）</summary>
internal sealed class TasksPage : Page
{
    private readonly StackPanel list = new();

    public override string NavKey => "tasks";
    public override UIElement? Title => K.Text("定时任务", 15, bold: true);
    public override UIElement? Actions => K.Btn("新建", () => W.Navigate(new TaskEditPage(null)), "primary", "plus");

    public override FrameworkElement Build()
    {
        list.Children.Add(K.Spinner(18));
        Ui.Run(Load);
        return K.Page(list);
    }

    private async Task Load()
    {
        try
        {
            var tasks = (await S.Api.GetList("/api/tasks")).Objs().ToList();
            Render(tasks);
        }
        catch (ApiException e)
        {
            list.Children.Clear();
            list.Children.Add(K.ErrorBar(e.Message));
        }
    }

    private void Render(List<JObj> tasks)
    {
        list.Children.Clear();
        if (tasks.Count == 0)
        {
            list.Children.Add(K.Empty("calendarClock", "还没有定时任务", K.Btn("新建定时任务", () => W.Navigate(new TaskEditPage(null)), "primary", "plus")));
            return;
        }
        var col = new StackPanel();
        foreach (var t in tasks)
        {
            if (col.Children.Count > 0) col.Children.Add(K.Sep());
            col.Children.Add(Row(t));
        }
        list.Children.Add(new Border { Background = Th.Card, BorderBrush = Th.Sep, BorderThickness = new Thickness(1), CornerRadius = new CornerRadius(12), Child = col });
    }

    public static UIElement? LastIcon(JObj? run) => run?.Str("status") switch
    {
        "success" => K.Tip(K.Icon("checkCircle", 15, Th.Success), "上次成功"),
        "failed" => K.Tip(K.Icon("xCircle", 15, Th.Danger), "上次失败"),
        "skipped" => K.Tip(K.Icon("skip", 14, Th.Text3), "上次跳过"),
        "running" => K.Tip(K.Spinner(14), "运行中"),
        "cancelled" => K.Tip(K.Icon("ban", 14, Th.Text3), "上次已取消"),
        _ => null,
    };

    private UIElement Row(JObj t)
    {
        var id = t.Str("id");
        var ws = t.Strs("workers");
        var wtext = ws.Count == 0 ? "不引用 worker" : string.Join("、", ws.Select(S.WorkerName));
        var enabled = t.Bool("enabled", true);
        var next = t.Long("next_run_at");
        var sub = K.Muted(Fmt.Schedule(t.Obj("schedule")) + " · " + wtext + (enabled && next > 0 ? " · 下次 " + Fmt.DateTimeText(next) : ""), 12.5);
        var mid = K.Col(3, K.Row(8, K.Text(t.Str("name"), 14, bold: true), LastIcon(t.Obj("last_run"))), sub);
        var sw = K.Switch(enabled, on => Ui.Run(async () =>
        {
            var body = TaskEditPage.InputOf(t);
            body["enabled"] = on;
            try
            {
                await S.Api.Put($"/api/tasks/{id}", body);
                await Load();
            }
            catch (ApiException e)
            {
                W.ShowToast(e.Message);
                await Load();
            }
        }));
        K.Tip(sw, "启用");
        var b = K.RowBtn(mid, () => W.Navigate(new TaskEditPage(t)), new Thickness(14, 10, 10, 10));
        return K.Bar(null, b, K.Margin(sw, 0, 0, 14, 0), 0);
    }
}

/// <summary>定时任务编辑页（新建 / 编辑），底部「立即执行一次」「删除」，下面是执行记录</summary>
internal sealed class TaskEditPage : Page
{
    private readonly JObj? task;
    private readonly StackPanel col = new();

    public TaskEditPage(JObj? task) { this.task = task; }

    public override string NavKey => "tasks";

    public override UIElement? Title => K.Row(4, K.IconBtn("chevronLeft", "返回", () => W.Navigate(new TasksPage())), K.Text(task == null ? "新建定时任务" : task.Str("name"), 15, bold: true));

    /// <summary>Task → TaskInput（回写用）</summary>
    public static JObj InputOf(JObj t) => Json.O(
        "name", t.Str("name"), "workers", t.ArrOrEmpty("workers"), "model", t.ObjOrEmpty("model"), "prompt", t.Str("prompt"),
        "permission", t.Str("permission", "full"), "disabled_mcp", t.ArrOrEmpty("disabled_mcp"), "schedule", t.ObjOrEmpty("schedule"),
        "missed", t.Str("missed", "catch_up"), "reuse_session", t.Bool("reuse_session"), "notify", t.ObjOrEmpty("notify"), "enabled", t.Bool("enabled", true));

    public override FrameworkElement Build()
    {
        var s = S;
        var t = task;
        var name = K.Input(t?.Str("name") ?? "");
        var workers = t?.Strs("workers") ?? new List<string>();
        var model = t?.Obj("model") ?? Settings.Shared.LastModel ?? (s.Models.FirstOrDefault() is { } m0 ? Json.O("provider_id", m0.Str("provider_id"), "model_id", m0.Str("model_id")) : null);
        var disabled = t?.Strs("disabled_mcp") ?? new List<string>();
        var prompt = K.Input(t?.Str("prompt") ?? "", multiline: true, minLines: 5);
        var permission = t?.Str("permission", "full") ?? "full";
        var form = ScheduleForm.FromJson(t?.Obj("schedule"));
        var missed = t?.Str("missed", "catch_up") ?? "catch_up";
        var reuse = K.Switch(t?.Bool("reuse_session") ?? false);
        var onSuccess = K.Switch(t?.ObjOrEmpty("notify").Bool("on_success") ?? false);
        var onFailure = K.Switch(t?.ObjOrEmpty("notify").Bool("on_failure", true) ?? true);
        var enabled = K.Switch(t?.Bool("enabled", true) ?? true);
        var err = new ContentControl();

        // worker 多选
        var workerBox = new WrapPanel();
        void RenderWorkers()
        {
            workerBox.Children.Clear();
            if (s.Workers.Count == 0) workerBox.Children.Add(K.Muted("没有分配给你的 worker（不引用也能执行）", 13));
            foreach (var w in s.Workers.Values.OrderBy(v => v.Str("name")))
            {
                var id = w.Str("id");
                var c = new CheckBox { IsChecked = workers.Contains(id), Margin = new Thickness(0, 4, 16, 4), Content = K.Row(5, K.Icon(Fmt.OsIcon(w.Str("os")), 13, Th.Text2), K.Text(w.Str("name"), 13)) };
                c.Click += (_, _) =>
                {
                    workers = c.IsChecked == true ? workers.Concat(new[] { id }).Distinct().ToList() : workers.Where(x => x != id).ToList();
                    Ui.Run(RenderMcp);
                };
                workerBox.Children.Add(c);
            }
        }

        // 模型
        var modelBtn = K.Dropdown(() => K.Text(s.Model(model)?.Str("name") ?? model?.Str("model_id") ?? "选择模型", 13), () =>
        {
            var m = new ContextMenu();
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

        // MCP 开关
        var mcpBox = new StackPanel();
        async Task RenderMcp()
        {
            var list = new List<JObj>();
            try
            {
                list.AddRange((await s.Api.GetList("/api/mcp")).Objs());
                foreach (var wid in workers)
                {
                    try { list.AddRange((await s.Api.GetList($"/api/workers/{wid}/mcp")).Objs()); }
                    catch (ApiException) { }
                }
            }
            catch (ApiException e)
            {
                mcpBox.Children.Clear();
                mcpBox.Children.Add(K.Muted(e.Message, 12));
                return;
            }
            mcpBox.Children.Clear();
            if (list.Count == 0) mcpBox.Children.Add(K.Muted("没有可用的 MCP", 13));
            foreach (var g in list.GroupBy(x => ChatPage.McpGroup(x, s)))
            {
                mcpBox.Children.Add(K.Margin(K.Muted(g.Key, 12), 0, 4, 0, 2));
                foreach (var x in g)
                {
                    var id = x.Str("id");
                    var c = new CheckBox { IsChecked = x.Bool("enabled", true) && !disabled.Contains(id), IsEnabled = x.Bool("enabled", true), Margin = new Thickness(0, 3, 0, 3), Content = K.Text(x.Str("name"), 13) };
                    c.Click += (_, _) => disabled = c.IsChecked == true ? disabled.Where(v => v != id).ToList() : disabled.Concat(new[] { id }).Distinct().ToList();
                    mcpBox.Children.Add(c);
                }
            }
        }

        // 计划
        var scheduleBox = new ContentControl();
        var preview = K.Muted("", 12, wrap: true);
        void RenderSchedule()
        {
            var time = K.Input($"{form.Hour:00}:{form.Minute:00}");
            time.Width = 90;
            time.TextChanged += (_, _) =>
            {
                if (DateTime.TryParseExact(time.Text.Trim(), new[] { "H:mm", "HH:mm" }, CultureInfo.InvariantCulture, DateTimeStyles.None, out var d))
                {
                    form.Hour = d.Hour;
                    form.Minute = d.Minute;
                }
            };
            UIElement content;
            switch (form.Mode)
            {
                case ScheduleForm.Daily:
                    content = K.Row(8, K.Text("时间", 13, Th.Text2), time);
                    break;
                case ScheduleForm.Weekly:
                    var days = new StackPanel { Orientation = Orientation.Horizontal };
                    foreach (var d in new[] { 1, 2, 3, 4, 5, 6, 0 })
                    {
                        var dd = d;
                        Button? b = null;
                        b = K.Btn(ScheduleForm.WeekName(d).Substring(1), () =>
                        {
                            if (!form.Days.Remove(dd)) form.Days.Add(dd);
                            Paint(b!, form.Days.Contains(dd));
                        });
                        b.Padding = new Thickness(10, 4, 10, 4);
                        b.Margin = new Thickness(0, 0, 4, 0);
                        Paint(b, form.Days.Contains(d));
                        days.Children.Add(b);
                    }
                    content = K.Col(8, days, K.Row(8, K.Text("时间", 13, Th.Text2), time));
                    break;
                case ScheduleForm.Hourly:
                    var minute = K.Input(form.Minute.ToString());
                    minute.Width = 60;
                    minute.TextChanged += (_, _) =>
                    {
                        if (int.TryParse(minute.Text, out var mm) && mm is >= 0 and <= 59) form.Minute = mm;
                    };
                    content = K.Row(8, K.Text("每小时第", 13, Th.Text2), minute, K.Text("分", 13, Th.Text2));
                    break;
                case ScheduleForm.Interval:
                    var mins = K.Input(form.IntervalMinutes.ToString());
                    mins.Width = 80;
                    mins.TextChanged += (_, _) =>
                    {
                        if (int.TryParse(mins.Text, out var v)) form.IntervalMinutes = v;
                    };
                    content = K.Row(8, K.Text("每隔", 13, Th.Text2), mins, K.Text("分钟（最少 5）", 13, Th.Text2));
                    break;
                case ScheduleForm.CronMode:
                    var expr = K.Input(form.Expr);
                    expr.FontFamily = Th.MonoFont;
                    void Preview()
                    {
                        form.Expr = expr.Text;
                        try
                        {
                            var next = Cron.Parse(expr.Text).Next(DateTime.Now, 3);
                            preview.Text = "接下来：" + string.Join("、", next.Select(x => Fmt.DateTimeText(Fmt.ToMs(x))));
                            preview.Foreground = Th.Text2;
                        }
                        catch (FormatException e)
                        {
                            preview.Text = e.Message;
                            preview.Foreground = Th.Danger;
                        }
                    }
                    expr.TextChanged += (_, _) => Preview();
                    Preview();
                    content = K.Col(6, K.Row(6, K.WithPlaceholder(expr, "分 时 日 月 周"), K.Info("5 段：分 时 日 月 周，按服务器时区执行。例：0 9 * * 1-5 是工作日 9 点")), preview);
                    ((FrameworkElement)((StackPanel)((StackPanel)content).Children[0]).Children[0]).Width = 240;
                    break;
                default:
                    var at = K.Input(form.OnceAt.ToString("yyyy-MM-dd HH:mm", CultureInfo.InvariantCulture));
                    at.Width = 170;
                    at.TextChanged += (_, _) =>
                    {
                        if (DateTime.TryParseExact(at.Text.Trim(), new[] { "yyyy-MM-dd HH:mm", "yyyy-M-d H:mm" }, CultureInfo.InvariantCulture, DateTimeStyles.None, out var d)) form.OnceAt = d;
                    };
                    content = K.Row(8, K.Text("执行时间", 13, Th.Text2), at, K.Muted("年-月-日 时:分", 12));
                    break;
            }
            scheduleBox.Content = content;
        }
        static void Paint(Button b, bool on)
        {
            b.Background = on ? Th.Primary : Th.Card;
            b.BorderBrush = on ? Th.Primary : Th.Sep;
            if (b.Content is TextBlock tb) tb.Foreground = on ? Th.OnPrimary : Th.Text;
        }

        RenderWorkers();
        RenderSchedule();
        Ui.Run(RenderMcp);

        Button? saveBtn = null;
        async Task Save()
        {
            err.Content = null;
            string? problem = null;
            if (name.Text.Trim().Length == 0) problem = "请填写名字";
            else if (prompt.Text.Trim().Length == 0) problem = "请填写提示词";
            else if (model == null) problem = "请选择模型";
            else problem = form.Validate();
            if (problem != null)
            {
                err.Content = K.ErrorBar(problem);
                return;
            }
            var body = Json.O("name", name.Text.Trim(), "workers", Json.A(workers), "model", model, "prompt", prompt.Text.Trim(), "permission", permission,
                "disabled_mcp", Json.A(disabled), "schedule", form.ToJson(), "missed", missed, "reuse_session", reuse.IsChecked == true,
                "notify", Json.O("on_success", onSuccess.IsChecked == true, "on_failure", onFailure.IsChecked == true), "enabled", enabled.IsChecked == true);
            saveBtn!.IsEnabled = false;
            try
            {
                if (t == null) await s.Api.Post("/api/tasks", body);
                else await s.Api.Put($"/api/tasks/{t.Str("id")}", body);
                W.Navigate(new TasksPage());
            }
            catch (ApiException e) { err.Content = K.ErrorBar(e.Message); }
            finally { saveBtn!.IsEnabled = true; }
        }
        saveBtn = K.Btn("保存", () => Ui.Run(Save), "primary");

        col.Children.Add(K.Section("",
            Pad(K.Field("名字", name)),
            Pad(K.Field("引用的 worker", workerBox)),
            Pad(K.Field("模型", modelBtn)),
            Pad(K.Field("提示词", prompt)),
            Pad(K.Field("权限档位", K.Segmented(Fmt.Permissions.Select(Fmt.PermissionLabel).ToList(), Array.IndexOf(Fmt.Permissions, permission), i => permission = Fmt.Permissions[i]))),
            Pad(K.Field("MCP", mcpBox))));
        col.Children.Add(K.Margin(K.Section("计划",
            Pad(K.Col(12, K.Segmented(ScheduleForm.Modes, form.Mode, i =>
            {
                form.Mode = i;
                RenderSchedule();
            }), scheduleBox)),
            K.SettingRow("错过时", K.Segmented(new[] { "上线后补跑", "跳过" }, missed == "skip" ? 1 : 0, i => missed = i == 1 ? "skip" : "catch_up"), "引用的 worker 有不在线的时候：等都上线后补跑一次，或者跳过这一次"),
            K.SettingRow("沿用同一个会话", reuse, "关闭时每次执行新开一个会话"),
            K.SettingRow("成功时通知", onSuccess),
            K.SettingRow("失败时通知", onFailure),
            K.SettingRow("启用", enabled)), 0, 18, 0, 0));
        col.Children.Add(K.Margin(err, 0, 12, 0, 0));
        var buttons = K.Row(8, saveBtn,
            t == null ? null : K.Btn("立即执行一次", () => Ui.Run(RunNow), "secondary", "play"),
            t == null ? null : K.Btn("删除", () => Ui.Run(Delete), "danger", "trash"));
        col.Children.Add(K.Margin(buttons, 0, 14, 0, 0));
        if (t != null)
        {
            var runs = new StackPanel();
            col.Children.Add(K.Margin(K.Text("执行记录", 13, Th.Text2, bold: true), 4, 26, 0, 8));
            col.Children.Add(runs);
            Ui.Run(() => LoadRuns(runs));
        }
        return K.Page(col);
    }

    private static FrameworkElement Pad(FrameworkElement e)
    {
        e.Margin = new Thickness(14, 12, 14, 12);
        return e;
    }

    private async Task RunNow()
    {
        try
        {
            var r = await S.Api.Post($"/api/tasks/{task!.Str("id")}/run");
            var sid = r.Str("session_id");
            if (sid.Length > 0) W.OpenSession(sid);
            else W.ShowToast("已开始执行");
        }
        catch (ApiException e) { W.ShowToast(e.Message); }
    }

    private async Task Delete()
    {
        if (!Dialog.Confirm("删除定时任务", $"删除「{task!.Str("name")}」？已经生成的会话保留。", "删除", danger: true)) return;
        try
        {
            await S.Api.Delete($"/api/tasks/{task.Str("id")}");
            W.Navigate(new TasksPage());
        }
        catch (ApiException e) { W.ShowToast(e.Message); }
    }

    private async Task LoadRuns(StackPanel host)
    {
        try
        {
            var runs = (await S.Api.GetList($"/api/tasks/{task!.Str("id")}/runs?limit=50")).Objs().ToList();
            host.Children.Clear();
            if (runs.Count == 0)
            {
                host.Children.Add(K.Margin(K.Muted("还没有执行过", 13), 4, 0, 0, 0));
                return;
            }
            var col = new StackPanel();
            foreach (var r in runs)
            {
                if (col.Children.Count > 0) col.Children.Add(K.Sep());
                var sid = r.Str("session_id");
                var summary = r.Str("error").Length > 0 ? r.Str("error") : r.Str("summary");
                var mid = K.Col(2, K.Row(8, K.Text(Fmt.DateTimeText(r.Long("started_at")), 13.5), K.Text(Fmt.RunStatusLabel(r.Str("status")), 12.5, r.Str("status") == "failed" ? Th.Danger : Th.Text2)),
                    summary.Length > 0 ? K.Muted(summary.Replace('\n', ' '), 12) : null);
                var row = K.RowBtn(K.Bar(TasksPage.LastIcon(r) ?? K.Icon("circle", 14, Th.Text3), mid, sid.Length > 0 ? K.Icon("chevronRight", 14, Th.Text3) : null, 10),
                    sid.Length > 0 ? () => W.OpenSession(sid) : null, new Thickness(14, 9, 12, 9));
                if (sid.Length == 0 && r.Str("session_id").Length == 0 && r.Str("status") != "skipped") K.Tip(row, "会话已删除");
                col.Children.Add(row);
            }
            host.Children.Add(new Border { Background = Th.Card, BorderBrush = Th.Sep, BorderThickness = new Thickness(1), CornerRadius = new CornerRadius(12), Child = col });
        }
        catch (ApiException e)
        {
            host.Children.Clear();
            host.Children.Add(K.ErrorBar(e.Message));
        }
    }
}
