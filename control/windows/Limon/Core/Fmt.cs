using System.Globalization;

namespace Limon;

/// <summary>文案与格式（docs/ui.md 5）。纯逻辑，不依赖界面，单元测试覆盖。</summary>
internal static class Fmt
{
    public static DateTime Local(long ms) => DateTimeOffset.FromUnixTimeMilliseconds(ms).LocalDateTime;

    public static long NowMs() => DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();

    public static long ToMs(DateTime local) => new DateTimeOffset(local).ToUnixTimeMilliseconds();

    /// <summary>今天 HH:mm，昨天「昨天 HH:mm」，今年 M月d日，更早 yyyy年M月d日</summary>
    public static string Time(long ms, DateTime? now = null)
    {
        if (ms <= 0) return "";
        var t = Local(ms);
        var n = now ?? DateTime.Now;
        if (t.Date == n.Date) return t.ToString("HH:mm", CultureInfo.InvariantCulture);
        if (t.Date == n.Date.AddDays(-1)) return "昨天 " + t.ToString("HH:mm", CultureInfo.InvariantCulture);
        if (t.Year == n.Year) return $"{t.Month}月{t.Day}日";
        return $"{t.Year}年{t.Month}月{t.Day}日";
    }

    /// <summary>带时间的完整写法（执行记录、下次执行）：今天 / 昨天 / 明天 HH:mm，其余 M月d日 HH:mm</summary>
    public static string DateTimeText(long ms, DateTime? now = null)
    {
        if (ms <= 0) return "";
        var t = Local(ms);
        var n = now ?? DateTime.Now;
        var hm = t.ToString("HH:mm", CultureInfo.InvariantCulture);
        if (t.Date == n.Date) return "今天 " + hm;
        if (t.Date == n.Date.AddDays(-1)) return "昨天 " + hm;
        if (t.Date == n.Date.AddDays(1)) return "明天 " + hm;
        if (t.Year == n.Year) return $"{t.Month}月{t.Day}日 {hm}";
        return $"{t.Year}年{t.Month}月{t.Day}日 {hm}";
    }

    /// <summary>会话列表分组：今天 / 昨天 / 7 天内 / 更早</summary>
    public static string Group(long ms, DateTime? now = null)
    {
        var t = Local(ms).Date;
        var n = (now ?? DateTime.Now).Date;
        if (t >= n) return "今天";
        if (t == n.AddDays(-1)) return "昨天";
        if (t > n.AddDays(-7)) return "7 天内";
        return "更早";
    }

    /// <summary>worker 离线时「最后在线」：刚刚 / n 分钟前 / n 小时前 / 时间</summary>
    public static string LastSeen(long ms, DateTime? now = null)
    {
        if (ms <= 0) return "从未在线";
        var n = now ?? DateTime.Now;
        var d = n - Local(ms);
        if (d.TotalMinutes < 1) return "刚刚";
        if (d.TotalMinutes < 60) return $"{(int)d.TotalMinutes} 分钟前";
        if (d.TotalHours < 24 && Local(ms).Date == n.Date) return $"{(int)d.TotalHours} 小时前";
        return Time(ms, n);
    }

    public static string Size(long bytes)
    {
        if (bytes < 1024) return bytes + " B";
        if (bytes < 1024 * 1024) return (bytes / 1024.0).ToString("0.#", CultureInfo.InvariantCulture) + " KB";
        if (bytes < 1024L * 1024 * 1024) return (bytes / 1024.0 / 1024).ToString("0.#", CultureInfo.InvariantCulture) + " MB";
        return (bytes / 1024.0 / 1024 / 1024).ToString("0.##", CultureInfo.InvariantCulture) + " GB";
    }

    public static readonly string[] Permissions = { "full", "confirm", "readonly" };

    public static string PermissionLabel(string p) => p switch
    {
        "readonly" => "只读",
        "confirm" => "危险操作需确认",
        _ => "完全信任",
    };

    /// <summary>输入区的简称</summary>
    public static string PermissionShort(string p) => p switch
    {
        "readonly" => "只读",
        "confirm" => "需确认",
        _ => "完全信任",
    };

    /// <summary>模型可调的思考等级（ModelInfo.efforts，由低到高）；老服务器不带该字段时为空 = 不能调</summary>
    public static List<string> Efforts(JObj? model) => model?.Strs("efforts") ?? new List<string>();

    /// <summary>换模型后当前思考等级不在新模型的档位里就清成空（模型默认）</summary>
    public static string ClampEffort(string effort, List<string> efforts) => effort.Length > 0 && efforts.Contains(effort) ? effort : "";

    /// <summary>思考等级中文名；空 = 模型默认，不认识的原样显示</summary>
    public static string EffortLabel(string e) => e switch
    {
        "" => "模型默认",
        "none" => "关闭",
        "minimal" => "最少",
        "low" => "低",
        "medium" => "中",
        "high" => "高",
        "xhigh" => "很高",
        "max" => "最高",
        _ => e,
    };

    public static string PermissionIcon(string p) => p switch
    {
        "readonly" => "eye",
        "confirm" => "shieldAlert",
        _ => "shieldCheck",
    };

    public static string OsIcon(string os) => os.ToLowerInvariant() switch
    {
        "macos" or "darwin" => "Fillapple",
        "windows" => "windows",
        "linux" => "linux",
        _ => "laptop",
    };

    public static string OsName(string os) => os.ToLowerInvariant() switch
    {
        "macos" or "darwin" => "macOS",
        "windows" => "Windows",
        "linux" => "Linux",
        _ => os,
    };

    public static string McpStateLabel(string s) => s switch
    {
        "connected" => "已连接",
        "connecting" => "连接中",
        "error" => "出错",
        "disabled" => "已停用",
        "offline" => "离线",
        _ => s.Length > 0 ? s : "未运行",
    };

    public static string NotificationIcon(string kind) => kind switch
    {
        "task_done" => "checkCircle",
        "task_failed" => "xCircle",
        "confirm" => "shieldAlert",
        "session_error" => "alertCircle",
        _ => "bell",
    };

    public static string RunStatusLabel(string s) => s switch
    {
        "running" => "运行中",
        "success" => "成功",
        "failed" => "失败",
        "skipped" => "已跳过",
        "cancelled" => "已取消",
        _ => s,
    };

    /// <summary>名字缩写（会话列表里 worker 的小标签）：取前 4 个字符</summary>
    public static string Abbrev(string name) => name.Length <= 4 ? name : name.Substring(0, 4);

    /// <summary>
    /// 计划的自然语言描述（docs/ui.md 3.7）：「每天 09:00」「每周一、三 09:00」「每小时第 5 分」「每 30 分钟」「12 月 6 日 08:00 一次」，其他 cron 原样显示。
    /// </summary>
    public static string Schedule(JObj? s, DateTime? now = null)
    {
        if (s == null) return "";
        switch (s.Str("kind"))
        {
            case "interval":
                var m = s.Long("minutes");
                return m % 60 == 0 && m >= 60 ? $"每 {m / 60} 小时" : $"每 {m} 分钟";
            case "once":
                var t = Local(s.Long("at"));
                var n = now ?? DateTime.Now;
                var hm = t.ToString("HH:mm", CultureInfo.InvariantCulture);
                return (t.Year == n.Year ? $"{t.Month}月{t.Day}日 " : $"{t.Year}年{t.Month}月{t.Day}日 ") + hm + " 一次";
            case "cron":
                var p = ScheduleForm.FromCron(s.Str("expr"));
                return p.Describe();
        }
        return "";
    }

    /// <summary>工具名的中文说明（工具卡片在渲染器里；这里给通知、确认等原生界面用）</summary>
    public static string ToolLabel(string tool) => tool switch
    {
        "run_command" => "执行命令",
        "read_file" => "读取文件",
        "write_file" => "写入文件",
        "edit_file" => "修改文件",
        "list_dir" => "列出目录",
        "search_files" => "搜索文件",
        "delete_path" or "delete_file" => "删除文件",
        "move_path" => "移动文件",
        "screenshot" => "截屏",
        "mouse" => "操作鼠标",
        "keyboard" => "操作键盘",
        "clipboard" => "剪贴板",
        "process_list" => "查看进程",
        "process_kill" => "结束进程",
        "system_info" => "系统信息",
        "open_app" => "打开应用",
        "use_worker" => "引用 worker",
        "generate_image" => "画图",
        _ => tool,
    };
}

/// <summary>
/// 定时任务编辑页的计划（分段控件：每天 / 每周 / 每小时 / 间隔 / Cron / 一次）与服务器 schedule JSON 互转。
/// </summary>
internal sealed class ScheduleForm
{
    public const int Daily = 0, Weekly = 1, Hourly = 2, Interval = 3, CronMode = 4, Once = 5;
    public static readonly string[] Modes = { "每天", "每周", "每小时", "间隔", "Cron", "一次" };
    private static readonly string[] WeekNames = { "日", "一", "二", "三", "四", "五", "六" };

    public int Mode = Daily;
    public int Hour = 9, Minute;
    /// <summary>每周选中的星期（0 = 周日）</summary>
    public SortedSet<int> Days = new() { 1 };
    public int IntervalMinutes = 30;
    public string Expr = "0 9 * * *";
    public DateTime OnceAt = DateTime.Now.Date.AddDays(1).AddHours(9);

    public static ScheduleForm FromJson(JObj? s)
    {
        if (s == null) return new ScheduleForm();
        return s.Str("kind") switch
        {
            "interval" => new ScheduleForm { Mode = Interval, IntervalMinutes = (int)s.Long("minutes", 30) },
            "once" => new ScheduleForm { Mode = Once, OnceAt = Fmt.Local(s.Long("at")) },
            _ => FromCron(s.Str("expr")),
        };
    }

    /// <summary>认得出的 cron 写法转成对应的模式，其余为 Cron 模式</summary>
    public static ScheduleForm FromCron(string expr)
    {
        var f = new ScheduleForm { Mode = CronMode, Expr = expr.Trim() };
        var p = f.Expr.Split(new[] { ' ', '\t' }, StringSplitOptions.RemoveEmptyEntries);
        if (p.Length != 5 || !int.TryParse(p[0], out var min) || min < 0 || min > 59 || p[2] != "*" || p[3] != "*") return f;
        if (p[1] == "*" && p[4] == "*")
        {
            f.Mode = Hourly;
            f.Minute = min;
            return f;
        }
        if (!int.TryParse(p[1], out var hour) || hour < 0 || hour > 23) return f;
        f.Hour = hour;
        f.Minute = min;
        if (p[4] == "*")
        {
            f.Mode = Daily;
            return f;
        }
        var days = new SortedSet<int>();
        foreach (var d in p[4].Split(','))
        {
            if (!int.TryParse(d, out var di) || di < 0 || di > 7) return f;
            days.Add(di % 7);
        }
        f.Mode = Weekly;
        f.Days = days;
        return f;
    }

    public string CronExpr() => Mode switch
    {
        Daily => $"{Minute} {Hour} * * *",
        Weekly => $"{Minute} {Hour} * * {string.Join(",", Days)}",
        Hourly => $"{Minute} * * * *",
        _ => Expr.Trim(),
    };

    /// <summary>检查输入，返回错误文案（null 表示可以保存）</summary>
    public string? Validate(DateTime? now = null)
    {
        switch (Mode)
        {
            case Weekly when Days.Count == 0: return "请至少选一天";
            case Interval when IntervalMinutes < 5: return "间隔最少 5 分钟";
            case CronMode:
                try { Cron.Parse(Expr); }
                catch (FormatException e) { return e.Message; }
                break;
            case Once when OnceAt <= (now ?? DateTime.Now): return "执行时间要晚于现在";
        }
        return null;
    }

    public JObj ToJson() => Mode switch
    {
        Interval => Json.O("kind", "interval", "minutes", IntervalMinutes),
        Once => Json.O("kind", "once", "at", Fmt.ToMs(OnceAt)),
        _ => Json.O("kind", "cron", "expr", CronExpr(), "tz", ""),
    };

    public string Describe()
    {
        var hm = $"{Hour:00}:{Minute:00}";
        return Mode switch
        {
            Daily => "每天 " + hm,
            Weekly => Days.Count == 7 ? "每天 " + hm : "每周" + string.Join("、", Days.Select(d => WeekNames[d])) + " " + hm,
            Hourly => Minute == 0 ? "每小时整点" : $"每小时第 {Minute} 分",
            Interval => IntervalMinutes % 60 == 0 ? $"每 {IntervalMinutes / 60} 小时" : $"每 {IntervalMinutes} 分钟",
            Once => $"{OnceAt.Month}月{OnceAt.Day}日 {OnceAt:HH:mm} 一次",
            _ => "Cron " + Expr,
        };
    }

    public static string WeekName(int d) => "周" + WeekNames[d % 7];
}

/// <summary>5 段 cron（分 时 日 月 周）：支持 *、数字、a-b、a,b、*/n、a-b/n；周 0 或 7 是周日。用于编辑时预览接下来几次执行时间。</summary>
internal sealed class Cron
{
    private readonly bool[] min = new bool[60], hour = new bool[24], dom = new bool[32], mon = new bool[13], dow = new bool[7];
    private bool domStar, dowStar;

    public static Cron Parse(string expr)
    {
        var p = expr.Trim().Split(new[] { ' ', '\t' }, StringSplitOptions.RemoveEmptyEntries);
        if (p.Length != 5) throw new FormatException("Cron 表达式要 5 段：分 时 日 月 周");
        var c = new Cron();
        Field(p[0], 0, 59, c.min, "分");
        Field(p[1], 0, 23, c.hour, "时");
        Field(p[2], 1, 31, c.dom, "日");
        Field(p[3], 1, 12, c.mon, "月");
        var dw = new bool[8];
        Field(p[4], 0, 7, dw, "周");
        for (var i = 0; i < 7; i++) c.dow[i] = dw[i];
        if (dw[7]) c.dow[0] = true;
        c.domStar = p[2] == "*";
        c.dowStar = p[4] == "*";
        return c;
    }

    private static void Field(string f, int lo, int hi, bool[] set, string name)
    {
        foreach (var part in f.Split(','))
        {
            var step = 1;
            var range = part;
            var slash = part.IndexOf('/');
            if (slash >= 0)
            {
                if (!int.TryParse(part.Substring(slash + 1), out step) || step <= 0) throw new FormatException($"「{name}」的步长不对：{part}");
                range = part.Substring(0, slash);
            }
            int a, b;
            if (range == "*") { a = lo; b = hi; }
            else if (range.IndexOf('-') >= 0)
            {
                var ab = range.Split('-');
                if (ab.Length != 2 || !int.TryParse(ab[0], out a) || !int.TryParse(ab[1], out b)) throw new FormatException($"「{name}」的范围不对：{part}");
            }
            else
            {
                if (!int.TryParse(range, out a)) throw new FormatException($"「{name}」写得不对：{part}");
                b = slash >= 0 ? hi : a;
            }
            if (a < lo || b > hi || a > b) throw new FormatException($"「{name}」超出范围 {lo}-{hi}：{part}");
            for (var i = a; i <= b; i += step) set[i] = true;
        }
    }

    private bool DayMatches(DateTime d)
    {
        var dm = dom[d.Day];
        var wm = dow[(int)d.DayOfWeek];
        // 标准 cron：日与周都限定时，满足其一即可
        if (!domStar && !dowStar) return dm || wm;
        return dm && wm;
    }

    /// <summary>从 after 之后（不含）起接下来的 count 个执行时间</summary>
    public List<DateTime> Next(DateTime after, int count)
    {
        var r = new List<DateTime>();
        var t = new DateTime(after.Year, after.Month, after.Day, after.Hour, after.Minute, 0).AddMinutes(1);
        var limit = after.AddYears(5);
        while (r.Count < count && t < limit)
        {
            if (!mon[t.Month])
            {
                t = new DateTime(t.Year, t.Month, 1).AddMonths(1);
                continue;
            }
            if (!DayMatches(t))
            {
                t = t.Date.AddDays(1);
                continue;
            }
            if (!hour[t.Hour])
            {
                t = t.Date.AddHours(t.Hour + 1);
                continue;
            }
            if (min[t.Minute]) r.Add(t);
            t = t.AddMinutes(1);
        }
        return r;
    }
}
