using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;

namespace Limon;

/// <summary>模态对话框：标题、内容、底部按钮。确认、输入、信息三种常用形式。</summary>
internal sealed class Dialog : Window
{
    public static Window? DefaultOwner;

    private readonly StackPanel buttons = new() { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right };
    private readonly ContentControl body = new();
    private readonly Border error = new() { Visibility = Visibility.Collapsed, Margin = new Thickness(0, 12, 0, 0) };

    public Dialog(string title, UIElement content, double width = 420, Window? owner = null)
    {
        Title = title;
        Width = width;
        SizeToContent = SizeToContent.Height;
        ResizeMode = ResizeMode.NoResize;
        ShowInTaskbar = false;
        WindowStartupLocation = WindowStartupLocation.CenterOwner;
        var o = owner ?? DefaultOwner;
        if (o is { IsLoaded: true, IsVisible: true }) Owner = o;
        else WindowStartupLocation = WindowStartupLocation.CenterScreen;
        Th.Setup(this);
        if (AppIcon.Image is { } img) Icon = img;
        body.Content = content;
        var root = new StackPanel { Margin = new Thickness(22, 18, 22, 18) };
        root.Children.Add(K.Margin(K.Title(title, 16), 0, 0, 0, 12));
        root.Children.Add(body);
        root.Children.Add(error);
        root.Children.Add(K.Margin(buttons, 0, 18, 0, 0));
        Content = root;
        PreviewKeyDown += (_, e) =>
        {
            if (e.Key == Key.Escape) Close();
        };
    }

    public Button AddButton(string text, string kind, Func<Task<bool>>? onClick = null, bool isDefault = false)
    {
        Button? b = null;
        b = K.Btn(text, () => Ui.Run(async () =>
        {
            if (onClick == null)
            {
                Close();
                return;
            }
            b!.IsEnabled = false;
            try
            {
                if (await onClick()) Close();
            }
            catch (Exception e) { ShowError(e.Message); }
            finally { b!.IsEnabled = true; }
        }), kind);
        b.IsDefault = isDefault;
        b.MinWidth = 76;
        if (buttons.Children.Count > 0) b.Margin = new Thickness(8, 0, 0, 0);
        buttons.Children.Add(b);
        return b;
    }

    public void ShowError(string msg)
    {
        error.Child = K.ErrorBar(msg);
        error.Visibility = msg.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
    }

    /// <summary>确认对话框（危险操作用红色按钮）</summary>
    public static bool Confirm(string title, string message, string ok = "确定", bool danger = false, Window? owner = null)
    {
        var d = new Dialog(title, K.Text(message, Th.FontSize, Th.Text2, wrap: true), 400, owner);
        var yes = false;
        d.AddButton("取消", "secondary");
        d.AddButton(ok, danger ? "dangerFill" : "primary", () =>
        {
            yes = true;
            return Task.FromResult(true);
        }, true);
        d.ShowDialog();
        return yes;
    }

    public static void Info(string title, string message, Window? owner = null)
    {
        var d = new Dialog(title, K.Text(message, Th.FontSize, Th.Text2, wrap: true), 400, owner);
        d.AddButton("好", "primary", null, true);
        d.ShowDialog();
    }

    /// <summary>输入一行文字；validate 返回 null 表示通过，否则是错误提示。取消返回 null。</summary>
    public static string? Prompt(string title, string label, string initial = "", string ok = "确定", Func<string, Task<string?>>? submit = null, Window? owner = null, bool password = false)
    {
        Control box = password ? new PasswordBox() : K.Input(initial);
        string Value() => box is PasswordBox pb ? pb.Password : ((TextBox)box).Text;
        var content = label.Length > 0 ? K.Field(label, box) : (UIElement)box;
        var d = new Dialog(title, content, 420, owner);
        string? result = null;
        d.AddButton("取消", "secondary");
        d.AddButton(ok, "primary", async () =>
        {
            var v = Value().Trim();
            if (submit != null)
            {
                var err = await submit(v);
                if (err != null)
                {
                    d.ShowError(err);
                    return false;
                }
            }
            result = v;
            return true;
        }, true);
        d.Loaded += (_, _) =>
        {
            box.Focus();
            if (box is TextBox t) t.SelectAll();
        };
        d.ShowDialog();
        return result;
    }
}

/// <summary>应用图标：取 exe 自带的图标（csproj 的 ApplicationIcon）</summary>
internal static class AppIcon
{
    private static ImageSource? image;
    private static System.Drawing.Icon? icon;

    public static System.Drawing.Icon? Icon
    {
        get
        {
            if (icon != null) return icon;
            try { icon = System.Drawing.Icon.ExtractAssociatedIcon(System.Reflection.Assembly.GetEntryAssembly()!.Location); }
            catch { }
            return icon;
        }
    }

    public static ImageSource? Image
    {
        get
        {
            if (image != null) return image;
            try
            {
                var ico = Icon;
                if (ico == null) return null;
                image = System.Windows.Interop.Imaging.CreateBitmapSourceFromHIcon(ico.Handle, Int32Rect.Empty, System.Windows.Media.Imaging.BitmapSizeOptions.FromEmptyOptions());
                image.Freeze();
            }
            catch { }
            return image;
        }
    }

    /// <summary>托盘用的小图标（16 / 20 / 24 / 32 由系统按 DPI 取，传原始 ico 文件路径更清晰）</summary>
    public static System.Drawing.Icon? TrayIcon(string? icoFile = null)
    {
        try
        {
            if (icoFile != null && System.IO.File.Exists(icoFile))
                return new System.Drawing.Icon(icoFile, System.Windows.Forms.SystemInformation.SmallIconSize);
        }
        catch { }
        return Icon;
    }
}

/// <summary>同一会话里只开一个：已在运行时通知那个显示窗口，自己退出。</summary>
internal sealed class SingleInstance : IDisposable
{
    private readonly Mutex mutex;
    private readonly EventWaitHandle signal;
    private RegisteredWaitHandle? wait;

    private SingleInstance(Mutex m, EventWaitHandle s)
    {
        mutex = m;
        signal = s;
    }

    public static SingleInstance? Acquire(string name)
    {
        var m = new Mutex(true, "Local\\" + name + ".Mutex", out var created);
        var s = new EventWaitHandle(false, EventResetMode.AutoReset, "Local\\" + name + ".Show");
        if (!created)
        {
            try { s.Set(); } catch { }
            m.Dispose();
            s.Dispose();
            return null;
        }
        return new SingleInstance(m, s);
    }

    public void OnShowRequested(Action a)
    {
        wait = ThreadPool.RegisterWaitForSingleObject(signal, (_, _) => a(), null, -1, false);
    }

    public void Dispose()
    {
        wait?.Unregister(null);
        try { mutex.ReleaseMutex(); } catch { }
        mutex.Dispose();
        signal.Dispose();
    }
}
