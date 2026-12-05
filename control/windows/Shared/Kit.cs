using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Threading;
using WpfPath = System.Windows.Shapes.Path;

namespace Limon;

/// <summary>界面小工具：三个 Windows 应用的界面都用代码搭，这里是常用控件的工厂方法。</summary>
internal static class K
{
    public static TextBlock Text(string s, double size = Th.FontSize, Brush? fg = null, bool bold = false, bool wrap = false)
    {
        var t = new TextBlock { Text = s, FontSize = size, Foreground = fg ?? Th.Text, VerticalAlignment = VerticalAlignment.Center };
        if (bold) t.FontWeight = FontWeights.SemiBold;
        if (wrap) t.TextWrapping = TextWrapping.Wrap;
        else t.TextTrimming = TextTrimming.CharacterEllipsis;
        return t;
    }

    public static TextBlock Muted(string s, double size = 12, bool wrap = false) => Text(s, size, Th.Text2, wrap: wrap);

    public static TextBlock Title(string s, double size = 17) => Text(s, size, bold: true);

    /// <summary>可选中复制的只读文字（地址、密钥）</summary>
    public static TextBox Selectable(string s, double size = Th.FontSize, bool mono = false)
    {
        var t = new TextBox
        {
            Text = s, IsReadOnly = true, BorderThickness = new Thickness(0), Background = Brushes.Transparent, Padding = new Thickness(0),
            FontSize = size, TextWrapping = TextWrapping.Wrap, Foreground = Th.Text,
        };
        if (mono) t.FontFamily = Th.MonoFont;
        return t;
    }

    public static FrameworkElement Icon(string name, double size = 16, Brush? brush = null, double stroke = 2) => Icons.Make(name, size, brush ?? Th.Text, stroke);

    public static Border Dot(Brush brush, double size = 8) => new() { Width = size, Height = size, CornerRadius = new CornerRadius(size / 2), Background = brush, VerticalAlignment = VerticalAlignment.Center };

    public static Border Sep(bool vertical = false) => vertical
        ? new Border { Width = 1, Background = Th.Sep }
        : new Border { Height = 1, Background = Th.Sep };

    public static T Margin<T>(T e, double l, double t, double r, double b) where T : FrameworkElement
    {
        e.Margin = new Thickness(l, t, r, b);
        return e;
    }

    public static T Tip<T>(T e, string tip) where T : FrameworkElement
    {
        e.ToolTip = tip;
        ToolTipService.SetInitialShowDelay(e, 400);
        return e;
    }

    // ---------- 按钮 ----------

    /// <summary>kind：primary（主色黄）/ secondary（描边）/ danger（红字描边）/ dangerFill（红底）/ ghost（无边框）</summary>
    public static Button Btn(string text, Action? onClick, string kind = "secondary", string? icon = null)
    {
        var b = new Button { Style = Styles.Get("l.Btn") };
        Brush fg = Th.Text;
        switch (kind)
        {
            case "primary":
                b.Background = Th.Primary;
                b.BorderBrush = Th.Primary;
                fg = Th.OnPrimary;
                break;
            case "danger":
                b.Background = Brushes.Transparent;
                b.BorderBrush = Th.Sep;
                fg = Th.Danger;
                break;
            case "dangerFill":
                b.Background = Th.Danger;
                b.BorderBrush = Th.Danger;
                fg = Brushes.White;
                break;
            case "ghost":
                b.Background = Brushes.Transparent;
                b.BorderBrush = Brushes.Transparent;
                fg = Th.Text2;
                break;
            default:
                b.Background = Th.Card;
                b.BorderBrush = Th.Sep;
                break;
        }
        b.Foreground = fg;
        AutomationName(b, text);
        var label = Text(text, Th.FontSize, fg, bold: kind == "primary");
        b.Content = icon == null ? label : Row(6, Icon(icon, 15, fg), label);
        if (onClick != null) b.Click += (_, _) => onClick();
        return b;
    }

    public static Button IconBtn(string icon, string tip, Action? onClick, double size = 18, Brush? brush = null)
    {
        var b = new Button { Style = Styles.Get("l.IconBtn"), Content = Icon(icon, size, brush ?? Th.Text2) };
        Tip(b, tip);
        AutomationName(b, tip);
        if (onClick != null) b.Click += (_, _) => onClick();
        return b;
    }

    /// <summary>整行可点的按钮（列表行）</summary>
    public static Button RowBtn(UIElement content, Action? onClick, Thickness? padding = null)
    {
        var b = new Button { Style = Styles.Get("l.RowBtn"), Content = content, Foreground = Th.Text };
        if (padding is { } p) b.Padding = p;
        if (onClick != null) b.Click += (_, _) => onClick();
        return b;
    }

    public static void AutomationName(DependencyObject d, string name) => System.Windows.Automation.AutomationProperties.SetName(d, name);

    /// <summary>文字链接</summary>
    public static TextBlock Link(string text, Action onClick, double size = 13)
    {
        var t = Text(text, size, Th.Accent);
        t.Cursor = Cursors.Hand;
        t.MouseLeftButtonUp += (_, e) =>
        {
            e.Handled = true;
            onClick();
        };
        t.MouseEnter += (_, _) => t.TextDecorations = TextDecorations.Underline;
        t.MouseLeave += (_, _) => t.TextDecorations = null;
        return t;
    }

    // ---------- 布局 ----------

    public static StackPanel Row(double gap, params UIElement?[] items)
    {
        var p = new StackPanel { Orientation = Orientation.Horizontal };
        var first = true;
        foreach (var it in items)
        {
            if (it == null) continue;
            if (!first && it is FrameworkElement fe && gap > 0) fe.Margin = new Thickness(gap + fe.Margin.Left, fe.Margin.Top, fe.Margin.Right, fe.Margin.Bottom);
            if (it is FrameworkElement f2 && f2.VerticalAlignment == VerticalAlignment.Stretch) f2.VerticalAlignment = VerticalAlignment.Center;
            p.Children.Add(it);
            first = false;
        }
        return p;
    }

    public static StackPanel Col(double gap, params UIElement?[] items)
    {
        var p = new StackPanel();
        var first = true;
        foreach (var it in items)
        {
            if (it == null) continue;
            if (!first && it is FrameworkElement fe && gap > 0) fe.Margin = new Thickness(fe.Margin.Left, gap + fe.Margin.Top, fe.Margin.Right, fe.Margin.Bottom);
            p.Children.Add(it);
            first = false;
        }
        return p;
    }

    /// <summary>左中右：左右自然宽度，中间占满</summary>
    public static Grid Bar(UIElement? left, UIElement? middle, UIElement? right, double gap = 8)
    {
        var g = new Grid();
        g.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        g.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        if (left != null) { Grid.SetColumn(left, 0); g.Children.Add(left); }
        if (middle != null)
        {
            Grid.SetColumn(middle, 1);
            if (middle is FrameworkElement m) m.Margin = new Thickness(left != null ? gap : 0, m.Margin.Top, right != null ? gap : 0, m.Margin.Bottom);
            g.Children.Add(middle);
        }
        if (right != null) { Grid.SetColumn(right, 2); g.Children.Add(right); }
        return g;
    }

    /// <summary>上中下：上下自然高度，中间占满</summary>
    public static Grid Stack(UIElement? top, UIElement middle, UIElement? bottom)
    {
        var g = new Grid();
        g.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        g.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        g.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        if (top != null) { Grid.SetRow(top, 0); g.Children.Add(top); }
        Grid.SetRow(middle, 1);
        g.Children.Add(middle);
        if (bottom != null) { Grid.SetRow(bottom, 2); g.Children.Add(bottom); }
        return g;
    }

    public static Border Card(UIElement child, double padding = 16) => new()
    {
        Background = Th.Card, BorderBrush = Th.Sep, BorderThickness = new Thickness(1), CornerRadius = new CornerRadius(12),
        Padding = new Thickness(padding), Child = child,
    };

    public static ScrollViewer Scroll(UIElement child) => new()
    {
        Content = child, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled,
        Focusable = false, PanningMode = PanningMode.VerticalOnly,
    };

    /// <summary>页面内容：居中、最大宽度，四周留白</summary>
    public static FrameworkElement Page(UIElement content, double maxWidth = 760)
    {
        var inner = new Border { Child = content, MaxWidth = maxWidth, Margin = new Thickness(24, 16, 24, 32), HorizontalAlignment = HorizontalAlignment.Stretch };
        return Scroll(inner);
    }

    /// <summary>分组标题 + 卡片</summary>
    public static FrameworkElement Section(string title, params UIElement?[] rows)
    {
        var col = new StackPanel();
        for (var i = 0; i < rows.Length; i++)
        {
            if (rows[i] == null) continue;
            if (col.Children.Count > 0) col.Children.Add(Sep());
            col.Children.Add(rows[i]);
        }
        var card = new Border { Background = Th.Card, BorderBrush = Th.Sep, BorderThickness = new Thickness(1), CornerRadius = new CornerRadius(12), Child = col, Padding = new Thickness(0, 2, 0, 2) };
        var head = title.Length > 0 ? Margin(Text(title, 13, Th.Text2, bold: true), 4, 0, 0, 8) : null;
        return Col(0, head, card);
    }

    /// <summary>设置行：左边标题（可带说明图标），右边控件</summary>
    public static FrameworkElement SettingRow(string label, UIElement? control, string? info = null, string? sub = null)
    {
        UIElement left = sub == null ? Text(label) : Col(2, Text(label), Muted(sub, 12, wrap: true));
        if (info != null) left = Row(6, left, Info(info));
        var g = Bar(null, left, control, 12);
        g.Margin = new Thickness(14, 10, 14, 10);
        g.MinHeight = 36;
        return g;
    }

    /// <summary>表单字段：上面小标题，下面控件</summary>
    public static FrameworkElement Field(string label, UIElement control, string? info = null)
    {
        UIElement head = Text(label, 13, Th.Text2);
        if (info != null) head = Row(6, head, Info(info));
        return Col(6, head, control);
    }

    /// <summary>(i) 图标：说明放在弹出提示里（docs/ui.md：不堆说明小字）</summary>
    public static FrameworkElement Info(string text)
    {
        var icon = Icon("info", 14, Th.Text3);
        var host = new Border { Background = Brushes.Transparent, Child = icon, Cursor = Cursors.Help, VerticalAlignment = VerticalAlignment.Center };
        host.ToolTip = new ToolTip { Content = new TextBlock { Text = text, TextWrapping = TextWrapping.Wrap, MaxWidth = 320 } };
        ToolTipService.SetInitialShowDelay(host, 100);
        ToolTipService.SetShowDuration(host, 60000);
        return host;
    }

    // ---------- 输入 ----------

    public static TextBox Input(string text = "", bool multiline = false, double minLines = 1)
    {
        var t = new TextBox { Text = text, FontSize = Th.FontSize };
        if (multiline)
        {
            t.AcceptsReturn = true;
            t.TextWrapping = TextWrapping.Wrap;
            t.VerticalContentAlignment = VerticalAlignment.Top;
            t.MinHeight = 18 * minLines + 16;
            t.VerticalScrollBarVisibility = ScrollBarVisibility.Auto;
        }
        return t;
    }

    /// <summary>带占位文字的输入框（占位文字盖在输入框上，有内容时隐藏）</summary>
    public static Grid WithPlaceholder(Control box, string placeholder)
    {
        var g = new Grid();
        g.Children.Add(box);
        var ph = new TextBlock
        {
            Text = placeholder, Foreground = Th.Text3, IsHitTestVisible = false, FontSize = box.FontSize,
            Margin = new Thickness(11, 8, 11, 8), VerticalAlignment = box is TextBox { AcceptsReturn: true } ? VerticalAlignment.Top : VerticalAlignment.Center,
            TextTrimming = TextTrimming.CharacterEllipsis,
        };
        g.Children.Add(ph);
        void Update() => ph.Visibility = (box is TextBox tb ? tb.Text.Length : box is PasswordBox pb ? pb.Password.Length : 0) > 0 ? Visibility.Collapsed : Visibility.Visible;
        if (box is TextBox t) t.TextChanged += (_, _) => Update();
        if (box is PasswordBox p) p.PasswordChanged += (_, _) => Update();
        Update();
        return g;
    }

    public static CheckBox Switch(bool on, Action<bool>? changed = null)
    {
        var c = new CheckBox { Style = Styles.Get("l.Switch"), IsChecked = on, VerticalAlignment = VerticalAlignment.Center };
        if (changed != null)
        {
            c.Checked += (_, _) => changed(true);
            c.Unchecked += (_, _) => changed(false);
        }
        return c;
    }

    public static CheckBox Check(string label, bool on, Action<bool>? changed = null)
    {
        var c = new CheckBox { Content = Text(label), IsChecked = on, Margin = new Thickness(0, 4, 0, 4) };
        if (changed != null)
        {
            c.Checked += (_, _) => changed(true);
            c.Unchecked += (_, _) => changed(false);
        }
        return c;
    }

    /// <summary>分段控件：一排按钮，选中的用主色底</summary>
    public static FrameworkElement Segmented(IList<string> options, int selected, Action<int> changed)
    {
        var border = new Border { Background = Th.Bg2, CornerRadius = new CornerRadius(10), Padding = new Thickness(3), HorizontalAlignment = HorizontalAlignment.Left };
        var row = new StackPanel { Orientation = Orientation.Horizontal };
        border.Child = row;
        var buttons = new List<Button>();
        void Paint()
        {
            for (var i = 0; i < buttons.Count; i++)
            {
                var on = i == selected;
                buttons[i].Background = on ? Th.Card : Brushes.Transparent;
                buttons[i].BorderBrush = on ? Th.Sep : Brushes.Transparent;
                ((TextBlock)buttons[i].Content).Foreground = on ? Th.Text : Th.Text2;
                ((TextBlock)buttons[i].Content).FontWeight = on ? FontWeights.SemiBold : FontWeights.Normal;
            }
        }
        for (var i = 0; i < options.Count; i++)
        {
            var idx = i;
            var b = new Button { Style = Styles.Get("l.Btn"), Content = Text(options[i], 13), Padding = new Thickness(12, 4, 12, 4) };
            b.Click += (_, _) =>
            {
                selected = idx;
                Paint();
                changed(idx);
            };
            buttons.Add(b);
            row.Children.Add(b);
        }
        Paint();
        return border;
    }

    /// <summary>下拉选择：按钮显示当前值，点开是菜单（样式比 ComboBox 好控制）</summary>
    public static Button Dropdown(Func<UIElement> label, Func<ContextMenu> menu, double? minWidth = null)
    {
        var b = new Button { Style = Styles.Get("l.Btn"), Background = Th.Card, BorderBrush = Th.Sep, Foreground = Th.Text, Padding = new Thickness(10, 5, 8, 5), HorizontalContentAlignment = HorizontalAlignment.Stretch };
        if (minWidth is { } w) b.MinWidth = w;
        void Refresh() => b.Content = Bar(null, label(), Icon("chevronDown", 14, Th.Text2), 6);
        Refresh();
        b.Click += (_, _) =>
        {
            var m = menu();
            m.PlacementTarget = b;
            m.Placement = PlacementMode.Bottom;
            m.Closed += (_, _) => Refresh();
            m.IsOpen = true;
        };
        b.Tag = (Action)Refresh;
        return b;
    }

    public static void RefreshDropdown(Button b) => (b.Tag as Action)?.Invoke();

    public static MenuItem Item(string header, Action? onClick, bool isChecked = false, string? gesture = null, bool enabled = true)
    {
        var m = new MenuItem { Header = header, IsChecked = isChecked, IsEnabled = enabled };
        if (gesture != null) m.InputGestureText = gesture;
        if (onClick != null) m.Click += (_, _) => onClick();
        return m;
    }

    /// <summary>菜单里的分组标题（不可点）</summary>
    public static MenuItem GroupHeader(string text) => new() { Header = Text(text, 12, Th.Text2, bold: true), IsEnabled = true, IsHitTestVisible = false, Focusable = false };

    // ---------- 状态 ----------

    /// <summary>转圈</summary>
    public static FrameworkElement Spinner(double size = 16, Brush? brush = null)
    {
        var path = new WpfPath
        {
            Data = Geometry.Parse("M12,3 a9,9 0 1 1 -9,9"), Stroke = brush ?? Th.Text2, StrokeThickness = 2.4,
            StrokeStartLineCap = PenLineCap.Round, StrokeEndLineCap = PenLineCap.Round, Width = 24, Height = 24,
        };
        var rot = new RotateTransform(0, 12, 12);
        path.RenderTransform = rot;
        var vb = new Viewbox { Width = size, Height = size, Child = path, VerticalAlignment = VerticalAlignment.Center };
        var anim = new System.Windows.Media.Animation.DoubleAnimation(0, 360, new Duration(TimeSpan.FromSeconds(0.9))) { RepeatBehavior = System.Windows.Media.Animation.RepeatBehavior.Forever };
        vb.Loaded += (_, _) => rot.BeginAnimation(RotateTransform.AngleProperty, anim);
        vb.Unloaded += (_, _) => rot.BeginAnimation(RotateTransform.AngleProperty, null);
        return vb;
    }

    /// <summary>空状态：图标 + 一句话 + 可选按钮</summary>
    public static FrameworkElement Empty(string icon, string text, UIElement? action = null)
    {
        var col = Col(12, Icon(icon, 36, Th.Text3, 1.6), Muted(text, 14, wrap: true), action);
        foreach (FrameworkElement c in col.Children) c.HorizontalAlignment = HorizontalAlignment.Center;
        col.HorizontalAlignment = HorizontalAlignment.Center;
        col.VerticalAlignment = VerticalAlignment.Center;
        col.Margin = new Thickness(24);
        return col;
    }

    /// <summary>错误提示条（红色）</summary>
    public static Border ErrorBar(string text) => new()
    {
        Background = Th.DangerSoft, CornerRadius = new CornerRadius(10), Padding = new Thickness(12, 8, 12, 8),
        Child = Row(8, Icon("alertCircle", 16, Th.Danger), Text(text, 13, Th.Danger, wrap: true)),
    };

    /// <summary>角标（未读数）</summary>
    public static Border Badge(int n)
    {
        var b = new Border
        {
            Background = Th.Danger, CornerRadius = new CornerRadius(8), MinWidth = 16, Height = 16, Padding = new Thickness(4, 0, 4, 0),
            Child = new TextBlock { Text = n > 99 ? "99+" : n.ToString(), FontSize = 10.5, Foreground = Brushes.White, FontWeight = FontWeights.SemiBold, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center },
            VerticalAlignment = VerticalAlignment.Center,
        };
        if (n <= 0) b.Visibility = Visibility.Collapsed;
        return b;
    }

    /// <summary>小标签（worker 名字、传输方式）</summary>
    public static Border Chip(string text, Brush? bg = null, Brush? fg = null, string? icon = null)
    {
        var fgb = fg ?? Th.Text2;
        UIElement content = icon == null ? Text(text, 12, fgb) : Row(4, Icon(icon, 12, fgb), Text(text, 12, fgb));
        return new Border { Background = bg ?? Th.Bg2, CornerRadius = new CornerRadius(6), Padding = new Thickness(6, 2, 6, 2), Child = content, VerticalAlignment = VerticalAlignment.Center };
    }
}

/// <summary>界面线程小工具</summary>
internal static class Ui
{
    public static Dispatcher D => Application.Current.Dispatcher;

    public static void Post(Action a)
    {
        var app = Application.Current;
        if (app == null) return;
        app.Dispatcher.BeginInvoke(a);
    }

    /// <summary>在界面线程上跑异步函数，异常记日志（不让它变成未观察的任务异常）</summary>
    public static async void Run(Func<Task> f)
    {
        try { await f(); }
        catch (Exception e) { Log.Error("界面任务异常：" + e); }
    }

    public static DispatcherTimer Every(int ms, Action a)
    {
        var t = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(ms) };
        t.Tick += (_, _) => a();
        t.Start();
        return t;
    }

    public static void After(int ms, Action a)
    {
        var t = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(ms) };
        t.Tick += (_, _) =>
        {
            t.Stop();
            a();
        };
        t.Start();
    }

    public static void OpenUrl(string url)
    {
        try { System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo(url) { UseShellExecute = true }); }
        catch (Exception e) { Log.Error("打开链接失败：" + e.Message); }
    }

    public static bool CopyText(string s)
    {
        for (var i = 0; i < 5; i++)
        {
            try
            {
                Clipboard.SetText(s);
                return true;
            }
            catch { Thread.Sleep(30); }
        }
        return false;
    }
}
