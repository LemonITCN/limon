using System.Diagnostics;
using System.IO;
using System.Text;

namespace Limon;

/// <summary>运行结果</summary>
internal sealed class ProcResult
{
    public int Code;
    public string Out = "";
    public string Err = "";
    public bool Ok => Code == 0;

    /// <summary>给人看的错误：命令行程序打印的「错误：...」去掉前缀</summary>
    public string Message
    {
        get
        {
            var s = (Err.Trim().Length > 0 ? Err : Out).Trim();
            if (s.StartsWith("错误：", StringComparison.Ordinal)) s = s.Substring(3);
            return s.Length > 0 ? s : $"命令执行失败（退出码 {Code}）";
        }
    }
}

/// <summary>调用同目录的命令行程序（limon-worker.exe / limon-server.exe）：不显示窗口，按 UTF-8 读输出。</summary>
internal static class Proc
{
    /// <summary>Windows 命令行参数转义（CommandLineToArgvW 规则）</summary>
    public static string Quote(string a)
    {
        if (a.Length > 0 && a.IndexOfAny(new[] { ' ', '\t', '"', '\n' }) < 0) return a;
        var sb = new StringBuilder("\"");
        var slashes = 0;
        foreach (var c in a)
        {
            if (c == '\\') { slashes++; continue; }
            if (c == '"')
            {
                sb.Append('\\', slashes * 2 + 1).Append('"');
                slashes = 0;
                continue;
            }
            sb.Append('\\', slashes).Append(c);
            slashes = 0;
        }
        sb.Append('\\', slashes * 2).Append('"');
        return sb.ToString();
    }

    public static string Join(IEnumerable<string> args) => string.Join(" ", args.Select(Quote));

    public static Task<ProcResult> Run(string exe, IEnumerable<string> args, int timeoutMs = 60_000, IDictionary<string, string>? env = null) => Task.Run(() =>
    {
        var psi = new ProcessStartInfo(exe, Join(args))
        {
            UseShellExecute = false, CreateNoWindow = true, RedirectStandardOutput = true, RedirectStandardError = true, RedirectStandardInput = true,
            StandardOutputEncoding = Encoding.UTF8, StandardErrorEncoding = Encoding.UTF8, WorkingDirectory = Path.GetDirectoryName(exe) ?? "",
        };
        if (env != null) foreach (var kv in env) psi.EnvironmentVariables[kv.Key] = kv.Value;
        var r = new ProcResult();
        try
        {
            using var p = Process.Start(psi)!;
            p.StandardInput.Close();
            var o = p.StandardOutput.ReadToEndAsync();
            var e = p.StandardError.ReadToEndAsync();
            if (!p.WaitForExit(timeoutMs))
            {
                try { p.Kill(); } catch { }
                r.Code = -1;
                r.Err = "命令执行超时";
                return r;
            }
            r.Code = p.ExitCode;
            r.Out = o.Result;
            r.Err = e.Result;
        }
        catch (Exception ex)
        {
            r.Code = -2;
            r.Err = "无法运行 " + Path.GetFileName(exe) + "：" + ex.Message;
        }
        return r;
    });

    /// <summary>
    /// 以管理员身份运行（UAC，runas）。提权的进程拿不到输出管道，所以经 cmd 把输出重定向到临时文件，结束后读回来。
    /// 用户在 UAC 里点「否」时返回 Code = 1223。
    /// </summary>
    public static Task<ProcResult> RunElevated(string exe, IEnumerable<string> args, int timeoutMs = 120_000) => Task.Run(() =>
    {
        var r = new ProcResult();
        var tmp = Path.Combine(Path.GetTempPath(), "limon-elevated-" + Guid.NewGuid().ToString("N").Substring(0, 10) + ".txt");
        try
        {
            // cmd /c ""程序" 参数 > "文件" 2>&1"：外层引号包住整条命令
            var inner = Quote(exe) + " " + Join(args) + " > " + Quote(tmp) + " 2>&1";
            var psi = new ProcessStartInfo("cmd.exe", "/d /s /c \"chcp 65001 >nul & " + inner + "\"")
            {
                UseShellExecute = true, Verb = "runas", WindowStyle = ProcessWindowStyle.Hidden, WorkingDirectory = Path.GetDirectoryName(exe) ?? "",
            };
            using var p = Process.Start(psi)!;
            if (!p.WaitForExit(timeoutMs))
            {
                r.Code = -1;
                r.Err = "命令执行超时";
                return r;
            }
            r.Code = p.ExitCode;
            if (File.Exists(tmp)) r.Out = File.ReadAllText(tmp, Encoding.UTF8);
        }
        catch (System.ComponentModel.Win32Exception ex) when (ex.NativeErrorCode == 1223)
        {
            r.Code = 1223;
            r.Err = "已取消（没有获得管理员权限）";
        }
        catch (Exception ex)
        {
            r.Code = -2;
            r.Err = "无法以管理员身份运行：" + ex.Message;
        }
        finally
        {
            try { if (File.Exists(tmp)) File.Delete(tmp); } catch { }
        }
        return r;
    });
}
