using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Media.Imaging;

namespace Limon;

/// <summary>
/// 吉祥物「柠檬宝宝」：透明底 PNG（assets/brand/limon-mascot-*.png，由 scripts/brand/gen-brand.py 生成），
/// 工程里以链接方式复制到 exe 旁的 Resources\。按显示尺寸 × 屏幕缩放挑够用的最小一张，缺文件时退回应用图标。
/// </summary>
internal static class Mascot
{
    /// <summary>assets/brand 里有的尺寸（像素）</summary>
    public static readonly int[] Sizes = { 32, 48, 64, 96, 128, 192, 256, 512 };

    private static readonly Dictionary<int, BitmapSource?> Cache = new();

    public static string FilePath(int px) => IOPath.Combine(AppDomain.CurrentDomain.BaseDirectory, "Resources", $"limon-mascot-{px}.png");

    /// <summary>读一张；读不到返回 null（不抛）</summary>
    public static BitmapSource? Load(int px)
    {
        if (Cache.TryGetValue(px, out var b)) return b;
        try { b = Decode(px); }
        catch { b = null; }
        Cache[px] = b;
        return b;
    }

    /// <summary>解码（selftest 用这个，失败时抛出原因）</summary>
    public static BitmapSource Decode(int px)
    {
        var bmp = new BitmapImage();
        bmp.BeginInit();
        bmp.CacheOption = BitmapCacheOption.OnLoad;
        bmp.UriSource = new Uri(FilePath(px), UriKind.Absolute);
        bmp.EndInit();
        bmp.Freeze();
        return bmp;
    }

    /// <summary>显示 size（DIP）时用的图：按 2 倍屏挑够用的最小一张，读不到时依次换更大、更小的</summary>
    public static ImageSource? Source(double size)
    {
        var need = size * 2;
        var order = Sizes.Where(p => p >= need).Concat(Sizes.Where(p => p < need).Reverse());
        foreach (var p in order)
            if (Load(p) is { } b) return b;
        return AppIcon.Image;
    }

    /// <summary>宝宝图像控件（正方形，高质量缩放）</summary>
    public static Image Image(double size, string? tip = null)
    {
        var img = new Image { Source = Source(size), Width = size, Height = size, Stretch = Stretch.Uniform, VerticalAlignment = VerticalAlignment.Center, SnapsToDevicePixels = true };
        RenderOptions.SetBitmapScalingMode(img, BitmapScalingMode.HighQuality);
        if (tip != null) img.ToolTip = tip;
        return img;
    }

    /// <summary>整页空状态：宝宝 + 一句话 + 可选按钮</summary>
    public static FrameworkElement Empty(string text, UIElement? action = null, double size = 72)
    {
        var img = Image(size);
        img.Margin = new Thickness(0, 0, 0, 2);
        var col = K.Col(12, img, K.Muted(text, 14, wrap: true), action);
        foreach (FrameworkElement c in col.Children)
        {
            c.HorizontalAlignment = HorizontalAlignment.Center;
            if (c is TextBlock tb)
            {
                tb.TextAlignment = TextAlignment.Center;
                tb.MaxWidth = 360;
            }
        }
        col.HorizontalAlignment = HorizontalAlignment.Center;
        col.VerticalAlignment = VerticalAlignment.Center;
        col.Margin = new Thickness(24);
        return col;
    }

    /// <summary>列表 / 分组里的小空状态：一行，宝宝在左，文字在右</summary>
    public static FrameworkElement Inline(string text, double size = 28)
    {
        var tb = K.Muted(text, 13, wrap: true);
        tb.VerticalAlignment = VerticalAlignment.Center;
        var g = new Grid();
        g.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        var img = Image(size);
        img.Margin = new Thickness(0, 0, 10, 0);
        g.Children.Add(img);
        Grid.SetColumn(tb, 1);
        g.Children.Add(tb);
        return g;
    }
}
