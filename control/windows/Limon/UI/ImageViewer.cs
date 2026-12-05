using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Imaging;

namespace Limon;

/// <summary>看大图（docs/renderer.md openImage）：深色背景，滚轮缩放、拖动平移、双击适应窗口，可保存。</summary>
internal sealed class ImageViewer : Window
{
    private readonly ScaleTransform scale = new(1, 1);
    private readonly TranslateTransform move = new();
    private readonly Image image = new() { Stretch = Stretch.None };
    private Point? dragFrom;
    private byte[]? data;

    public static void Open(Window owner, Api api, string id, string name)
    {
        var v = new ImageViewer(name) { Owner = owner };
        v.Show();
        Ui.Run(async () =>
        {
            try { v.SetData(await api.Download($"/api/attachments/{id}")); }
            catch (ApiException e) { v.ShowError(e.Message); }
        });
    }

    private ImageViewer(string name)
    {
        Title = name.Length > 0 ? name : "图片";
        Width = 1000;
        Height = 720;
        WindowStartupLocation = WindowStartupLocation.CenterOwner;
        Th.Setup(this);
        Background = Th.B(0xFF0E0F10u);
        if (AppIcon.Image is { } ic) Icon = ic;
        var tg = new TransformGroup();
        tg.Children.Add(scale);
        tg.Children.Add(move);
        image.RenderTransform = tg;
        image.RenderTransformOrigin = new Point(0.5, 0.5);
        var stage = new Grid { Background = Brushes.Transparent, ClipToBounds = true };
        stage.Children.Add(image);
        stage.Children.Add(K.Spinner(28, Brushes.White));
        stage.MouseWheel += (_, e) => Zoom(e.Delta > 0 ? 1.15 : 1 / 1.15);
        stage.MouseLeftButtonDown += (_, e) =>
        {
            if (e.ClickCount == 2)
            {
                Fit();
                return;
            }
            dragFrom = e.GetPosition(stage);
            stage.CaptureMouse();
        };
        stage.MouseMove += (_, e) =>
        {
            if (dragFrom is not { } f) return;
            var p = e.GetPosition(stage);
            move.X += p.X - f.X;
            move.Y += p.Y - f.Y;
            dragFrom = p;
        };
        stage.MouseLeftButtonUp += (_, _) =>
        {
            dragFrom = null;
            stage.ReleaseMouseCapture();
        };
        var white = Th.B(0xFFE6E6E6u);
        var bar = K.Row(4,
            K.IconBtn("minus", "缩小", () => Zoom(1 / 1.25), 18, white),
            K.IconBtn("plus", "放大", () => Zoom(1.25), 18, white),
            K.IconBtn("fit", "适应窗口", Fit, 18, white),
            K.IconBtn("download", "保存", Save, 18, white));
        bar.HorizontalAlignment = HorizontalAlignment.Center;
        bar.Margin = new Thickness(0, 8, 0, 10);
        Content = K.Stack(null, stage, bar);
        KeyDown += (_, e) =>
        {
            if (e.Key == Key.Escape) Close();
        };
        SizeChanged += (_, _) => Fit();
    }

    private void SetData(byte[] bytes)
    {
        data = bytes;
        try
        {
            var bi = new BitmapImage();
            bi.BeginInit();
            bi.StreamSource = new MemoryStream(bytes);
            bi.CacheOption = BitmapCacheOption.OnLoad;
            bi.EndInit();
            bi.Freeze();
            image.Source = bi;
            if (((Grid)image.Parent).Children.Count > 1) ((Grid)image.Parent).Children.RemoveAt(1);
            Fit();
        }
        catch (Exception e) { ShowError("图片格式无法显示：" + e.Message); }
    }

    private void ShowError(string m)
    {
        var g = (Grid)image.Parent;
        if (g.Children.Count > 1) g.Children.RemoveAt(1);
        g.Children.Add(K.Text(m, 14, Brushes.White, wrap: true));
    }

    private void Fit()
    {
        if (image.Source is not BitmapSource b || image.Parent is not FrameworkElement stage || stage.ActualWidth <= 0) return;
        var k = Math.Min(1, Math.Min(stage.ActualWidth / b.Width, stage.ActualHeight / b.Height));
        scale.ScaleX = scale.ScaleY = k;
        move.X = move.Y = 0;
    }

    private void Zoom(double f)
    {
        var k = Math.Max(0.05, Math.Min(16, scale.ScaleX * f));
        scale.ScaleX = scale.ScaleY = k;
    }

    private void Save()
    {
        if (data == null) return;
        var ext = ChatPage.SniffMime(data) switch { "image/jpeg" => ".jpg", "image/gif" => ".gif", "image/webp" => ".webp", _ => ".png" };
        var name = Title;
        if (IOPath.GetExtension(name).Length == 0) name += ext;
        var dlg = new Microsoft.Win32.SaveFileDialog { FileName = name };
        if (dlg.ShowDialog(this) != true) return;
        try { File.WriteAllBytes(dlg.FileName, data); }
        catch (Exception e) { Dialog.Info("保存失败", e.Message, this); }
    }
}
