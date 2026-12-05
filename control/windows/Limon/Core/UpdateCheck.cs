using System.Security.Cryptography;
using System.Text;

namespace Limon;

/// <summary>
/// 检查更新的纯逻辑（docs/spec.md 10、docs/security.md 5）：挑安装包、验签名清单、核对 SHA-256、文件名带新版本号。
/// 验签由内核 verifyRelease("control", …) 做（control 发布公钥编进内核，与 crates/limon-update/keys/control.pub 同一份），
/// 这里把验签当成参数传进来，单元测试换成测试密钥。
/// </summary>
internal static class UpdateCheck
{
    /// <summary>验签名清单：通过返回 文件名 → SHA-256（小写十六进制），不通过返回 null</summary>
    public delegate Dictionary<string, string>? SumsVerifier(string sums, string signature);

    public static string AssetName(string version) => $"limon-control-{version}-windows-x86_64.zip";

    /// <summary>比较 a.b.c 版本号：a 比 b 新</summary>
    public static bool Newer(string a, string b)
    {
        static long[] P(string s) => s.Trim().TrimStart('v').Split('.').Select(x => long.TryParse(x, out var n) ? n : 0).ToArray();
        var x = P(a);
        var y = P(b);
        for (var i = 0; i < Math.Max(x.Length, y.Length); i++)
        {
            var u = i < x.Length ? x[i] : 0;
            var v = i < y.Length ? y[i] : 0;
            if (u != v) return u > v;
        }
        return false;
    }

    /// <summary>解析 SHA256SUMS.txt：「hex  文件名」每行一个，返回 文件名 → 小写 hex</summary>
    public static Dictionary<string, string> ParseSums(string text)
    {
        var r = new Dictionary<string, string>(StringComparer.Ordinal);
        foreach (var raw in text.Split('\n'))
        {
            var l = raw.Trim();
            var sp = l.IndexOfAny(new[] { ' ', '\t' });
            if (sp != 64) continue;
            var name = l.Substring(sp).Trim().TrimStart('*');
            if (name.Length > 0) r[name] = l.Substring(0, 64).ToLowerInvariant();
        }
        return r;
    }

    public static string Sha256Hex(byte[] data)
    {
        using var h = SHA256.Create();
        var d = h.ComputeHash(data);
        var sb = new StringBuilder(64);
        foreach (var b in d) sb.Append(b.ToString("x2"));
        return sb.ToString();
    }

    /// <summary>
    /// 核对一个下载好的安装包：签名清单验签通过、清单里有这个文件、SHA-256 一致、文件名带新版本号。返回 null 表示通过，否则是错误文案。
    /// </summary>
    public static string? VerifyPackage(SumsVerifier verify, byte[] sums, string sig, string fileName, string version, byte[] file)
    {
        var map = verify(Encoding.UTF8.GetString(sums), sig.Trim());
        if (map == null) return "发布签名不对，拒绝升级";
        if (!map.TryGetValue(fileName, out var want)) return "签名清单里没有这个安装包";
        if (fileName.IndexOf("-" + version + "-", StringComparison.Ordinal) < 0) return "安装包的版本号不对";
        if (Sha256Hex(file) != want.ToLowerInvariant()) return "安装包校验失败（SHA-256 不一致），请重试";
        return null;
    }
}
