using WinForms = System.Windows.Forms;

namespace Limon;

/// <summary>托盘图标（WinForms NotifyIcon）：左键单击显示主窗口，右键菜单，气泡通知（Windows 10 起显示为系统通知）。</summary>
internal sealed class Tray : IDisposable
{
    private readonly WinForms.NotifyIcon icon;
    private readonly WinForms.ContextMenuStrip menu = new();
    private Action? balloonClick;

    public Tray(string text, System.Drawing.Icon? ico, Action onOpen)
    {
        icon = new WinForms.NotifyIcon { Text = text, Icon = ico, Visible = true, ContextMenuStrip = menu };
        icon.MouseClick += (_, e) =>
        {
            if (e.Button == WinForms.MouseButtons.Left) Ui.Post(onOpen);
        };
        icon.BalloonTipClicked += (_, _) =>
        {
            var a = balloonClick;
            balloonClick = null;
            if (a != null) Ui.Post(a);
        };
        menu.Font = new System.Drawing.Font("Microsoft YaHei UI", 9f);
    }

    /// <summary>重建右键菜单：(文字, 点击)；文字为 "-" 是分隔线；点击为 null 是灰色说明行</summary>
    public void SetMenu(IEnumerable<(string text, Action? click)> items)
    {
        menu.Items.Clear();
        foreach (var (text, click) in items)
        {
            if (text == "-")
            {
                menu.Items.Add(new WinForms.ToolStripSeparator());
                continue;
            }
            var it = new WinForms.ToolStripMenuItem(text) { Enabled = click != null };
            if (click != null) it.Click += (_, _) => Ui.Post(click);
            menu.Items.Add(it);
        }
    }

    public string Text
    {
        set => icon.Text = value.Length > 63 ? value.Substring(0, 63) : value;
    }

    public void SetIcon(System.Drawing.Icon? ico)
    {
        if (ico != null) icon.Icon = ico;
    }

    public void Notify(string title, string body, Action? onClick = null, bool error = false)
    {
        balloonClick = onClick;
        icon.ShowBalloonTip(5000, title, body.Length > 0 ? body : " ", error ? WinForms.ToolTipIcon.Warning : WinForms.ToolTipIcon.None);
    }

    public void Dispose()
    {
        icon.Visible = false;
        icon.Dispose();
        menu.Dispose();
    }
}
