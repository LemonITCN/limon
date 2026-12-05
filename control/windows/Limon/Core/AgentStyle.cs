using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using WpfPath = System.Windows.Shapes.Path;

namespace Limon;

/// <summary>
/// 智能体图标与颜色（docs/platform.md 1.1：存名字，不认识的用 bot / lemon）。
/// 路径取自 Lucide（ISC 许可），由 control/linux/src/agent_icons.rs 的 SVG 转成 WPF 路径语法；另带几个文件浏览器用的图标。
/// </summary>
internal static class AgentStyle
{
    public static readonly string[] IconNames = { "bot", "sparkles", "code", "terminal", "languages", "book-open", "pen-line", "file-text", "search", "globe", "brain", "lightbulb", "calculator", "chart-line", "database", "server", "monitor", "cpu", "shield", "wrench", "palette", "image", "camera", "music", "mail", "calendar", "clock", "briefcase", "graduation-cap", "heart", "star", "rocket", "map", "shopping-cart", "messages-square", "list-checks", "folder", "user", "flask-conical", "scale" };

    /// <summary>(名字, 显示名, 色值)</summary>
    public static readonly (string name, string label, uint argb)[] Colors =
    {
        ("lemon", "柠檬黄", 0xFFE0C200u), ("green", "绿", 0xFF3DB83Au), ("teal", "青", 0xFF14A3A3u), ("blue", "蓝", 0xFF2A62D6u), ("indigo", "靛", 0xFF5B5BD6u),
        ("purple", "紫", 0xFF9B51E0u), ("pink", "粉", 0xFFE5488Au), ("red", "红", 0xFFE5484Du), ("orange", "橙", 0xFFF08C00u), ("gray", "灰", 0xFF6B7280u),
    };

    private static readonly Dictionary<string, string> Paths = new()
    {
        ["bot"] = "M 12 8 V 4 H 8 M 6 8 H 18 A 2 2 0 0 1 20 10 V 18 A 2 2 0 0 1 18 20 H 6 A 2 2 0 0 1 4 18 V 10 A 2 2 0 0 1 6 8 Z M 2 14 h 2 M 20 14 h 2 M 15 13 v 2 M 9 13 v 2",
        ["sparkles"] = "M 11.017 2.814 a 1 1 0 0 1 1.966 0 l 1.051 5.558 a 2 2 0 0 0 1.594 1.594 l 5.558 1.051 a 1 1 0 0 1 0 1.966 l -5.558 1.051 a 2 2 0 0 0 -1.594 1.594 l -1.051 5.558 a 1 1 0 0 1 -1.966 0 l -1.051 -5.558 a 2 2 0 0 0 -1.594 -1.594 l -5.558 -1.051 a 1 1 0 0 1 0 -1.966 l 5.558 -1.051 a 2 2 0 0 0 1.594 -1.594 z M 20 2 v 4 M 22 4 h -4 M 2 20 A 2 2 0 1 0 6 20 A 2 2 0 1 0 2 20 Z",
        ["code"] = "M 16 18 l 6 -6 l -6 -6 M 8 6 l -6 6 l 6 6",
        ["terminal"] = "M 12 19 h 8 M 4 17 l 6 -6 l -6 -6",
        ["languages"] = "M 5 8 l 6 6 M 4 14 l 6 -6 l 2 -3 M 2 5 h 12 M 7 2 h 1 M 22 22 l -5 -10 l -5 10 M 14 18 h 6",
        ["book-open"] = "M 12 7 v 14 M 3 18 a 1 1 0 0 1 -1 -1 V 4 a 1 1 0 0 1 1 -1 h 5 a 4 4 0 0 1 4 4 a 4 4 0 0 1 4 -4 h 5 a 1 1 0 0 1 1 1 v 13 a 1 1 0 0 1 -1 1 h -6 a 3 3 0 0 0 -3 3 a 3 3 0 0 0 -3 -3 z",
        ["pen-line"] = "M 13 21 h 8 M 21.174 6.812 a 1 1 0 0 0 -3.986 -3.987 L 3.842 16.174 a 2 2 0 0 0 -.5 .83 l -1.321 4.352 a .5 .5 0 0 0 .623 .622 l 4.353 -1.32 a 2 2 0 0 0 .83 -.497 z",
        ["file-text"] = "M 6 22 a 2 2 0 0 1 -2 -2 V 4 a 2 2 0 0 1 2 -2 h 8 a 2.4 2.4 0 0 1 1.704 .706 l 3.588 3.588 A 2.4 2.4 0 0 1 20 8 v 12 a 2 2 0 0 1 -2 2 z M 14 2 v 5 a 1 1 0 0 0 1 1 h 5 M 10 9 H 8 M 16 13 H 8 M 16 17 H 8",
        ["search"] = "M 21 21 l -4.34 -4.34 M 3 11 A 8 8 0 1 0 19 11 A 8 8 0 1 0 3 11 Z",
        ["globe"] = "M 2 12 A 10 10 0 1 0 22 12 A 10 10 0 1 0 2 12 Z M 12 2 a 14.5 14.5 0 0 0 0 20 a 14.5 14.5 0 0 0 0 -20 M 2 12 h 20",
        ["brain"] = "M 12 18 V 5 M 15 13 a 4.17 4.17 0 0 1 -3 -4 a 4.17 4.17 0 0 1 -3 4 M 17.598 6.5 A 3 3 0 1 0 12 5 a 3 3 0 1 0 -5.598 1.5 M 17.997 5.125 a 4 4 0 0 1 2.526 5.77 M 18 18 a 4 4 0 0 0 2 -7.464 M 19.967 17.483 A 4 4 0 1 1 12 18 a 4 4 0 1 1 -7.967 -.517 M 6 18 a 4 4 0 0 1 -2 -7.464 M 6.003 5.125 a 4 4 0 0 0 -2.526 5.77",
        ["lightbulb"] = "M 15 14 c .2 -1 .7 -1.7 1.5 -2.5 c 1 -.9 1.5 -2.2 1.5 -3.5 A 6 6 0 0 0 6 8 c 0 1 .2 2.2 1.5 3.5 c .7 .7 1.3 1.5 1.5 2.5 M 9 18 h 6 M 10 22 h 4",
        ["calculator"] = "M 6 2 H 18 A 2 2 0 0 1 20 4 V 20 A 2 2 0 0 1 18 22 H 6 A 2 2 0 0 1 4 20 V 4 A 2 2 0 0 1 6 2 Z M 8 6 L 16 6 M 16 14 L 16 18 M 16 10 h .01 M 12 10 h .01 M 8 10 h .01 M 12 14 h .01 M 8 14 h .01 M 12 18 h .01 M 8 18 h .01",
        ["chart-line"] = "M 3 3 v 16 a 2 2 0 0 0 2 2 h 16 M 19 9 l -5 5 l -4 -4 l -3 3",
        ["database"] = "M 3 5 A 9 3 0 1 0 21 5 A 9 3 0 1 0 3 5 Z M 3 5 V 19 A 9 3 0 0 0 21 19 V 5 M 3 12 A 9 3 0 0 0 21 12",
        ["server"] = "M 4 2 H 20 A 2 2 0 0 1 22 4 V 8 A 2 2 0 0 1 20 10 H 4 A 2 2 0 0 1 2 8 V 4 A 2 2 0 0 1 4 2 Z M 4 14 H 20 A 2 2 0 0 1 22 16 V 20 A 2 2 0 0 1 20 22 H 4 A 2 2 0 0 1 2 20 V 16 A 2 2 0 0 1 4 14 Z M 6 6 L 6.01 6 M 6 18 L 6.01 18",
        ["monitor"] = "M 4 3 H 20 A 2 2 0 0 1 22 5 V 15 A 2 2 0 0 1 20 17 H 4 A 2 2 0 0 1 2 15 V 5 A 2 2 0 0 1 4 3 Z M 8 21 L 16 21 M 12 17 L 12 21",
        ["cpu"] = "M 12 20 v 2 M 12 2 v 2 M 17 20 v 2 M 17 2 v 2 M 2 12 h 2 M 2 17 h 2 M 2 7 h 2 M 20 12 h 2 M 20 17 h 2 M 20 7 h 2 M 7 20 v 2 M 7 2 v 2 M 6 4 H 18 A 2 2 0 0 1 20 6 V 18 A 2 2 0 0 1 18 20 H 6 A 2 2 0 0 1 4 18 V 6 A 2 2 0 0 1 6 4 Z M 9 8 H 15 A 1 1 0 0 1 16 9 V 15 A 1 1 0 0 1 15 16 H 9 A 1 1 0 0 1 8 15 V 9 A 1 1 0 0 1 9 8 Z",
        ["shield"] = "M 20 13 c 0 5 -3.5 7.5 -7.66 8.95 a 1 1 0 0 1 -.67 -.01 C 7.5 20.5 4 18 4 13 V 6 a 1 1 0 0 1 1 -1 c 2 0 4.5 -1.2 6.24 -2.72 a 1.17 1.17 0 0 1 1.52 0 C 14.51 3.81 17 5 19 5 a 1 1 0 0 1 1 1 z",
        ["wrench"] = "M 14.7 6.3 a 1 1 0 0 0 0 1.4 l 1.6 1.6 a 1 1 0 0 0 1.4 0 l 3.106 -3.105 c .32 -.322 .863 -.22 .983 .218 a 6 6 0 0 1 -8.259 7.057 l -7.91 7.91 a 1 1 0 0 1 -2.999 -3 l 7.91 -7.91 a 6 6 0 0 1 7.057 -8.259 c .438 .12 .54 .662 .219 .984 z",
        ["palette"] = "M 12 22 a 1 1 0 0 1 0 -20 a 10 9 0 0 1 10 9 a 5 5 0 0 1 -5 5 h -2.25 a 1.75 1.75 0 0 0 -1.4 2.8 l .3 .4 a 1.75 1.75 0 0 1 -1.4 2.8 z M 13 6.5 A 0.5 0.5 0 1 0 14 6.5 A 0.5 0.5 0 1 0 13 6.5 Z M 17 10.5 A 0.5 0.5 0 1 0 18 10.5 A 0.5 0.5 0 1 0 17 10.5 Z M 6 12.5 A 0.5 0.5 0 1 0 7 12.5 A 0.5 0.5 0 1 0 6 12.5 Z M 8 7.5 A 0.5 0.5 0 1 0 9 7.5 A 0.5 0.5 0 1 0 8 7.5 Z",
        ["image"] = "M 5 3 H 19 A 2 2 0 0 1 21 5 V 19 A 2 2 0 0 1 19 21 H 5 A 2 2 0 0 1 3 19 V 5 A 2 2 0 0 1 5 3 Z M 7 9 A 2 2 0 1 0 11 9 A 2 2 0 1 0 7 9 Z M 21 15 l -3.086 -3.086 a 2 2 0 0 0 -2.828 0 L 6 21",
        ["camera"] = "M 13.997 4 a 2 2 0 0 1 1.76 1.05 l .486 .9 A 2 2 0 0 0 18.003 7 H 20 a 2 2 0 0 1 2 2 v 9 a 2 2 0 0 1 -2 2 H 4 a 2 2 0 0 1 -2 -2 V 9 a 2 2 0 0 1 2 -2 h 1.997 a 2 2 0 0 0 1.759 -1.048 l .489 -.904 A 2 2 0 0 1 10.004 4 z M 9 13 A 3 3 0 1 0 15 13 A 3 3 0 1 0 9 13 Z",
        ["music"] = "M 9 18 V 5 l 12 -2 v 13 M 3 18 A 3 3 0 1 0 9 18 A 3 3 0 1 0 3 18 Z M 15 16 A 3 3 0 1 0 21 16 A 3 3 0 1 0 15 16 Z",
        ["mail"] = "M 22 7 l -8.991 5.727 a 2 2 0 0 1 -2.009 0 L 2 7 M 4 4 H 20 A 2 2 0 0 1 22 6 V 18 A 2 2 0 0 1 20 20 H 4 A 2 2 0 0 1 2 18 V 6 A 2 2 0 0 1 4 4 Z",
        ["calendar"] = "M 8 2 v 4 M 16 2 v 4 M 5 4 H 19 A 2 2 0 0 1 21 6 V 20 A 2 2 0 0 1 19 22 H 5 A 2 2 0 0 1 3 20 V 6 A 2 2 0 0 1 5 4 Z M 3 10 h 18",
        ["clock"] = "M 2 12 A 10 10 0 1 0 22 12 A 10 10 0 1 0 2 12 Z M 12 6 v 6 l 4 2",
        ["briefcase"] = "M 16 20 V 4 a 2 2 0 0 0 -2 -2 h -4 a 2 2 0 0 0 -2 2 v 16 M 4 6 H 20 A 2 2 0 0 1 22 8 V 18 A 2 2 0 0 1 20 20 H 4 A 2 2 0 0 1 2 18 V 8 A 2 2 0 0 1 4 6 Z",
        ["graduation-cap"] = "M 21.42 10.922 a 1 1 0 0 0 -.019 -1.838 L 12.83 5.18 a 2 2 0 0 0 -1.66 0 L 2.6 9.08 a 1 1 0 0 0 0 1.832 l 8.57 3.908 a 2 2 0 0 0 1.66 0 z M 22 10 v 6 M 6 12.5 V 16 a 6 3 0 0 0 12 0 v -3.5",
        ["heart"] = "M 2 9.5 a 5.5 5.5 0 0 1 9.591 -3.676 a .56 .56 0 0 0 .818 0 A 5.49 5.49 0 0 1 22 9.5 c 0 2.29 -1.5 4 -3 5.5 l -5.492 5.313 a 2 2 0 0 1 -3 .019 L 5 15 c -1.5 -1.5 -3 -3.2 -3 -5.5",
        ["star"] = "M 11.525 2.295 a .53 .53 0 0 1 .95 0 l 2.31 4.679 a 2.123 2.123 0 0 0 1.595 1.16 l 5.166 .756 a .53 .53 0 0 1 .294 .904 l -3.736 3.638 a 2.123 2.123 0 0 0 -.611 1.878 l .882 5.14 a .53 .53 0 0 1 -.771 .56 l -4.618 -2.428 a 2.122 2.122 0 0 0 -1.973 0 L 6.396 21.01 a .53 .53 0 0 1 -.77 -.56 l .881 -5.139 a 2.122 2.122 0 0 0 -.611 -1.879 L 2.16 9.795 a .53 .53 0 0 1 .294 -.906 l 5.165 -.755 a 2.122 2.122 0 0 0 1.597 -1.16 z",
        ["rocket"] = "M 12 15 v 5 s 3.03 -.55 4 -2 c 1.08 -1.62 0 -5 0 -5 M 4.5 16.5 c -1.5 1.26 -2 5 -2 5 s 3.74 -.5 5 -2 c .71 -.84 .7 -2.13 -.09 -2.91 a 2.18 2.18 0 0 0 -2.91 -.09 M 9 12 a 22 22 0 0 1 2 -3.95 A 12.88 12.88 0 0 1 22 2 c 0 2.72 -.78 7.5 -6 11 a 22.4 22.4 0 0 1 -4 2 z M 9 12 H 4 s .55 -3.03 2 -4 c 1.62 -1.08 5 .05 5 .05",
        ["map"] = "M 14.106 5.553 a 2 2 0 0 0 1.788 0 l 3.659 -1.83 A 1 1 0 0 1 21 4.619 v 12.764 a 1 1 0 0 1 -.553 .894 l -4.553 2.277 a 2 2 0 0 1 -1.788 0 l -4.212 -2.106 a 2 2 0 0 0 -1.788 0 l -3.659 1.83 A 1 1 0 0 1 3 19.381 V 6.618 a 1 1 0 0 1 .553 -.894 l 4.553 -2.277 a 2 2 0 0 1 1.788 0 z M 15 5.764 v 15 M 9 3.236 v 15",
        ["shopping-cart"] = "M 7 21 A 1 1 0 1 0 9 21 A 1 1 0 1 0 7 21 Z M 18 21 A 1 1 0 1 0 20 21 A 1 1 0 1 0 18 21 Z M 2.05 2.05 h 2 l 2.66 12.42 a 2 2 0 0 0 2 1.58 h 9.78 a 2 2 0 0 0 1.95 -1.57 l 1.65 -7.43 H 5.12",
        ["messages-square"] = "M 16 10 a 2 2 0 0 1 -2 2 H 6.828 a 2 2 0 0 0 -1.414 .586 l -2.202 2.202 A .71 .71 0 0 1 2 14.286 V 4 a 2 2 0 0 1 2 -2 h 10 a 2 2 0 0 1 2 2 z M 20 9 a 2 2 0 0 1 2 2 v 10.286 a .71 .71 0 0 1 -1.212 .502 l -2.202 -2.202 A 2 2 0 0 0 17.172 19 H 10 a 2 2 0 0 1 -2 -2 v -1",
        ["list-checks"] = "M 13 5 h 8 M 13 12 h 8 M 13 19 h 8 M 3 17 l 2 2 l 4 -4 M 3 7 l 2 2 l 4 -4",
        ["folder"] = "M 20 20 a 2 2 0 0 0 2 -2 V 8 a 2 2 0 0 0 -2 -2 h -7.9 a 2 2 0 0 1 -1.69 -.9 L 9.6 3.9 A 2 2 0 0 0 7.93 3 H 4 a 2 2 0 0 0 -2 2 v 13 a 2 2 0 0 0 2 2 Z",
        ["user"] = "M 19 21 v -2 a 4 4 0 0 0 -4 -4 H 9 a 4 4 0 0 0 -4 4 v 2 M 8 7 A 4 4 0 1 0 16 7 A 4 4 0 1 0 8 7 Z",
        ["flask-conical"] = "M 14 2 v 6 a 2 2 0 0 0 .245 .96 l 5.51 10.08 A 2 2 0 0 1 18 22 H 6 a 2 2 0 0 1 -1.755 -2.96 l 5.51 -10.08 A 2 2 0 0 0 10 8 V 2 M 6.453 15 h 11.094 M 8.5 2 h 7",
        ["scale"] = "M 12 3 v 18 M 19 8 l 3 8 a 5 5 0 0 1 -6 0 z V 7 M 3 7 h 1 a 17 17 0 0 0 8 -2 a 17 17 0 0 0 8 2 h 1 M 5 8 l 3 8 a 5 5 0 0 1 -6 0 z V 7 M 7 21 h 10",
        ["paperclip"] = "M 16 6 l -8.414 8.586 a 2 2 0 0 0 2.829 2.829 l 8.414 -8.586 a 4 4 0 1 0 -5.657 -5.657 l -8.379 8.551 a 6 6 0 1 0 8.485 8.485 l 8.379 -8.551",
        ["upload"] = "M 12 3 v 12 M 17 8 l -5 -5 l -5 5 M 21 15 v 4 a 2 2 0 0 1 -2 2 H 5 a 2 2 0 0 1 -2 -2 v -4",
        ["hard-drive"] = "M 10 16 h .01 M 2.212 11.577 a 2 2 0 0 0 -.212 .896 V 18 a 2 2 0 0 0 2 2 h 16 a 2 2 0 0 0 2 -2 v -5.527 a 2 2 0 0 0 -.212 -.896 L 18.55 5.11 A 2 2 0 0 0 16.76 4 H 7.24 a 2 2 0 0 0 -1.79 1.11 z M 21.946 12.013 H 2.054 M 6 16 h .01",
        ["house"] = "M 15 21 v -8 a 1 1 0 0 0 -1 -1 h -4 a 1 1 0 0 0 -1 1 v 8 M 3 10 a 2 2 0 0 1 .709 -1.528 l 7 -6 a 2 2 0 0 1 2.582 0 l 7 6 A 2 2 0 0 1 21 10 v 9 a 2 2 0 0 1 -2 2 H 5 a 2 2 0 0 1 -2 -2 z",
        ["folder-up"] = "M 20 20 a 2 2 0 0 0 2 -2 V 8 a 2 2 0 0 0 -2 -2 h -7.9 a 2 2 0 0 1 -1.69 -.9 L 9.6 3.9 A 2 2 0 0 0 7.93 3 H 4 a 2 2 0 0 0 -2 2 v 13 a 2 2 0 0 0 2 2 Z M 12 10 v 6 M 9 13 l 3 -3 l 3 3",
        ["file"] = "M 6 22 a 2 2 0 0 1 -2 -2 V 4 a 2 2 0 0 1 2 -2 h 8 a 2.4 2.4 0 0 1 1.704 .706 l 3.588 3.588 A 2.4 2.4 0 0 1 20 8 v 12 a 2 2 0 0 1 -2 2 z M 14 2 v 5 a 1 1 0 0 0 1 1 h 5",
        ["arrow-left"] = "M 12 19 l -7 -7 l 7 -7 M 19 12 H 5",
        ["eye-off"] = "M 10.733 5.076 a 10.744 10.744 0 0 1 11.205 6.575 a 1 1 0 0 1 0 .696 a 10.747 10.747 0 0 1 -1.444 2.49 M 14.084 14.158 a 3 3 0 0 1 -4.242 -4.242 M 17.479 17.499 a 10.75 10.75 0 0 1 -15.417 -5.151 a 1 1 0 0 1 0 -.696 a 10.75 10.75 0 0 1 4.446 -5.143 M 2 2 l 20 20",
    };

    private static readonly Dictionary<string, Geometry> Cache = new();

    public static Brush ColorBrush(string name)
    {
        if (name.StartsWith("#", StringComparison.Ordinal) && name.Length == 7 && uint.TryParse(name.Substring(1), System.Globalization.NumberStyles.HexNumber, null, out var rgb)) return Th.B(0xFF000000u | rgb);
        foreach (var c in Colors) if (c.name == name) return Th.B(c.argb);
        return Th.B(0xFFE0C200u);
    }

    public static Geometry Geometry(string name)
    {
        if (!Paths.ContainsKey(name)) name = "bot";
        if (Cache.TryGetValue(name, out var g)) return g;
        g = System.Windows.Media.Geometry.Parse(Paths[name]);
        g.Freeze();
        Cache[name] = g;
        return g;
    }

    public static bool Has(string name) => Paths.ContainsKey(name);

    /// <summary>线条图标（不带底色）</summary>
    public static FrameworkElement Icon(string name, double size, Brush brush, double stroke = 2)
    {
        var p = new WpfPath
        {
            Data = Geometry(name), Stroke = brush, StrokeThickness = stroke, StrokeStartLineCap = PenLineCap.Round, StrokeEndLineCap = PenLineCap.Round,
            StrokeLineJoin = PenLineJoin.Round, Width = 24, Height = 24, Stretch = Stretch.None,
        };
        return new Viewbox { Width = size, Height = size, Child = p, IsHitTestVisible = false, VerticalAlignment = VerticalAlignment.Center };
    }

    /// <summary>智能体徽标：颜色圆角方块上的白色线条图标</summary>
    public static Border Badge(string icon, string color, double size = 28)
    {
        return new Border
        {
            Width = size, Height = size, CornerRadius = new CornerRadius(size * 0.28), Background = ColorBrush(color), VerticalAlignment = VerticalAlignment.Center,
            Child = new Border { Padding = new Thickness(size * 0.2), Child = Icon(icon, size * 0.6, Brushes.White, 2.2) },
        };
    }

    /// <summary>默认智能体 Limon 的徽标：柠檬宝宝（透明底，与 Badge 同尺寸占位，悬停显示「Limon」）</summary>
    public static FrameworkElement MascotBadge(double size = 28) => Mascot.Image(size, "Limon");

    /// <summary>智能体对应的回复者信息，传给对话渲染器 setAssistant（docs/renderer.md）：默认智能体只传名字，自定义智能体带颜色名</summary>
    public static JObj Assistant(JObj? agent) => agent == null ? Json.O("name", "Limon") : Json.O("name", agent.Str("name"), "color", agent.Str("color") is { Length: > 0 } c ? c : "lemon");
}
