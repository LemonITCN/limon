using System.Diagnostics;
using System.IO;
using System.IO.Compression;
using System.Text;
using System.Windows.Threading;

namespace Limon;

/// <summary>
/// 检查更新（docs/spec.md 10）：启动后与每 6 小时经服务器查一次 control 的新版本；用户同意后下载 limon-control-&lt;v&gt;-windows-x86_64.zip，
/// 验签名清单（Ed25519，control 发布公钥）与 SHA-256，解压到 %LOCALAPPDATA%\Limon\updates，再由一个 PowerShell 小脚本等本程序退出后覆盖程序目录并重新打开。
/// 程序目录不可写时（装在 Program Files 等）打开下载好的文件夹，让用户手动替换。
/// </summary>
internal sealed class Updater
{
    private readonly MainWindow w;
    private DispatcherTimer? timer;
    private bool busy;

    public Updater(MainWindow w) { this.w = w; }

    public void Start()
    {
        Stop();
        Ui.After(10_000, () => CheckNow(false));
        timer = Ui.Every(6 * 3600 * 1000, () => CheckNow(false));
    }

    public void Stop()
    {
        timer?.Stop();
        timer = null;
    }

    public void CheckNow(bool manual) => Ui.Run(() => Check(manual));

    private async Task Check(bool manual)
    {
        var s = w.State;
        if (s == null || busy) return;
        JObj latest;
        try { latest = await s.Api.Get("/api/update/latest?component=control&os=windows&arch=x86_64&format=zip"); }
        catch (ApiException e)
        {
            if (manual) Dialog.Info("检查更新", e.Message);
            return;
        }
        var v = latest.Str("version");
        var name = UpdateCheck.AssetName(v);
        var file = latest.ArrOrEmpty("files").Objs().FirstOrDefault(f => f.Str("name") == name);
        if (v.Length == 0 || !UpdateCheck.Newer(v, AppInfo.Version) || file == null)
        {
            if (manual) Dialog.Info("检查更新", $"已是最新版本（{AppInfo.Version}）。");
            return;
        }
        if (!manual && Settings.Shared.SkippedVersion == v) return;
        var notes = latest.Str("notes").Trim();
        var content = K.Col(10, K.Text($"Limon {v} 可以更新了（当前 {AppInfo.Version}）。", 14, Th.Text, wrap: true),
            notes.Length > 0 ? new System.Windows.Controls.ScrollViewer { MaxHeight = 240, Content = K.Text(notes, 13, Th.Text2, wrap: true), VerticalScrollBarVisibility = System.Windows.Controls.ScrollBarVisibility.Auto } : null);
        var d = new Dialog("有新版本", content, 460);
        var go = false;
        d.AddButton("跳过这个版本", "ghost", () =>
        {
            Settings.Shared.SkippedVersion = v;
            return Task.FromResult(true);
        });
        d.AddButton("稍后", "secondary");
        d.AddButton("下载并安装", "primary", () =>
        {
            go = true;
            return Task.FromResult(true);
        }, true);
        d.ShowDialog();
        if (go) await Install(s.Api, v, file, latest.Str("sums_url"), latest.Str("sig_url"));
    }

    private async Task Install(Api api, string version, JObj file, string sumsUrl, string sigUrl)
    {
        busy = true;
        w.ShowToast("正在下载新版本…");
        try
        {
            var sums = await api.Download(sumsUrl);
            var sig = Encoding.UTF8.GetString(await api.Download(sigUrl));
            var zip = await api.Download(file.Str("url"));
            var err = UpdateCheck.VerifyPackage(CoreVerify, sums, sig, file.Str("name"), version, zip);
            if (err != null)
            {
                Dialog.Info("无法更新", err);
                return;
            }
            var dir = IOPath.Combine(AppInfo.LocalDir, "updates", version);
            var appDir = await Task.Run(() => Extract(zip, dir));
            if (appDir == null)
            {
                Dialog.Info("无法更新", "安装包里没有 Limon.exe");
                return;
            }
            var target = AppInfo.BaseDir.TrimEnd('\\');
            if (!Writable(target))
            {
                Dialog.Info("请手动更新", $"程序所在的文件夹不能直接写入。新版本已下载并校验，接下来会打开它所在的文件夹，请关闭 Limon 后用里面的文件替换 {target}。");
                Process.Start(new ProcessStartInfo("explorer.exe", Proc.Quote(appDir)) { UseShellExecute = true });
                return;
            }
            StartSwap(appDir, target);
            MainWindow.Instance?.Quit();
        }
        catch (ApiException e) { Dialog.Info("下载失败", e.Message); }
        catch (Exception e) { Dialog.Info("更新失败", e.Message); }
        finally { busy = false; }
    }

    /// <summary>内核验签（control 发布公钥编在内核里）</summary>
    private static Dictionary<string, string>? CoreVerify(string sums, string sig)
    {
        try { return LimonClientMethods.VerifyRelease("control", sums, sig).ToDictionary(f => f.Name, f => f.Sha256, StringComparer.Ordinal); }
        catch (Exception e)
        {
            Log.Error("验签失败：" + e.Message);
            return null;
        }
    }

    /// <summary>解压，返回含 Limon.exe 的目录</summary>
    private static string? Extract(byte[] zip, string dir)
    {
        if (Directory.Exists(dir)) Directory.Delete(dir, true);
        Directory.CreateDirectory(dir);
        var full = Path.GetFullPath(dir) + Path.DirectorySeparatorChar;
        using (var za = new ZipArchive(new MemoryStream(zip), ZipArchiveMode.Read))
        {
            foreach (var e in za.Entries)
            {
                var dest = Path.GetFullPath(Path.Combine(dir, e.FullName));
                if (!dest.StartsWith(full, StringComparison.OrdinalIgnoreCase)) throw new InvalidDataException("安装包里有不安全的路径");
                if (e.FullName.EndsWith("/", StringComparison.Ordinal)) { Directory.CreateDirectory(dest); continue; }
                Directory.CreateDirectory(Path.GetDirectoryName(dest)!);
                e.ExtractToFile(dest, true);
            }
        }
        return Directory.GetFiles(dir, "Limon.exe", SearchOption.AllDirectories).Select(Path.GetDirectoryName).FirstOrDefault();
    }

    private static bool Writable(string dir)
    {
        try
        {
            var probe = Path.Combine(dir, ".limon-write-test");
            File.WriteAllText(probe, "");
            File.Delete(probe);
            return true;
        }
        catch { return false; }
    }

    private static string Ps(string s) => "'" + s.Replace("'", "''") + "'";

    /// <summary>写一个 PowerShell 脚本：等本进程退出 → 覆盖程序目录 → 打开新程序 → 删掉下载的文件</summary>
    private static void StartSwap(string src, string dst)
    {
        var pid = Process.GetCurrentProcess().Id;
        var log = Path.Combine(AppInfo.LocalDir, "update.log");
        var script = $@"$ErrorActionPreference = 'Continue'
try {{ Wait-Process -Id {pid} -Timeout 60 -ErrorAction SilentlyContinue }} catch {{ }}
Start-Sleep -Milliseconds 600
$ok = $false
for ($i = 0; $i -lt 30 -and -not $ok; $i++) {{
  try {{ Copy-Item -Path (Join-Path {Ps(src)} '*') -Destination {Ps(dst)} -Recurse -Force -ErrorAction Stop; $ok = $true }}
  catch {{ Add-Content -Path {Ps(log)} -Value (""$(Get-Date -Format s) 覆盖失败，重试："" + $_.Exception.Message); Start-Sleep -Milliseconds 700 }}
}}
Add-Content -Path {Ps(log)} -Value (""$(Get-Date -Format s) 更新"" + $(if ($ok) {{ '完成' }} else {{ '失败' }}))
Start-Process -FilePath (Join-Path {Ps(dst)} 'Limon.exe')
if ($ok) {{ Remove-Item -Recurse -Force -Path {Ps(src)} -ErrorAction SilentlyContinue }}
Remove-Item -Force -Path $MyInvocation.MyCommand.Path -ErrorAction SilentlyContinue
";
        var path = Path.Combine(Path.GetTempPath(), "limon-update-" + Guid.NewGuid().ToString("N").Substring(0, 8) + ".ps1");
        File.WriteAllText(path, script, new UTF8Encoding(true));
        Process.Start(new ProcessStartInfo("powershell.exe", "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File " + Proc.Quote(path))
        {
            UseShellExecute = false, CreateNoWindow = true,
        });
    }
}
