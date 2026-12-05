namespace Limon;

/// <summary>简单日志：写到各应用数据目录里的 ui.log（超过 2 MB 改名为 ui.log.1）</summary>
internal static class Log
{
    public static string? FilePath;
    private static readonly object Lock = new();

    public static void Init(string path)
    {
        FilePath = path;
        try
        {
            var fi = new System.IO.FileInfo(path);
            if (fi.Exists && fi.Length > 2 << 20)
            {
                var old = path + ".1";
                if (System.IO.File.Exists(old)) System.IO.File.Delete(old);
                System.IO.File.Move(path, old);
            }
        }
        catch { }
    }

    public static void Info(string s) => Write("INFO", s);

    public static void Error(string s) => Write("ERROR", s);

    private static void Write(string level, string s)
    {
        var line = $"{DateTime.Now:yyyy-MM-dd HH:mm:ss.fff} {level} {s}";
        System.Diagnostics.Debug.WriteLine(line);
        var path = FilePath;
        if (path == null) return;
        lock (Lock)
        {
            try { System.IO.File.AppendAllText(path, line + Environment.NewLine); }
            catch { }
        }
    }
}
