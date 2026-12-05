using System.IO;
using System.Security.Cryptography;
using System.Text;

namespace Limon;

/// <summary>
/// 登录令牌用 DPAPI（当前用户）加密后存 %APPDATA%\Limon\session.dat（docs/security.md 1）。
/// 内容是 {server, token, username}；换了用户或机器解不开，视为未登录。
/// </summary>
internal static class SecureStore
{
    private static readonly byte[] Entropy = Encoding.UTF8.GetBytes("limon-control-token-v1");
    private static string FilePath => IOPath.Combine(AppInfo.DataDir, "session.dat");

    public static byte[] Protect(string text) => ProtectedData.Protect(Encoding.UTF8.GetBytes(text), Entropy, DataProtectionScope.CurrentUser);

    public static string Unprotect(byte[] data) => Encoding.UTF8.GetString(ProtectedData.Unprotect(data, Entropy, DataProtectionScope.CurrentUser));

    public static void Save(string server, string token, string username)
    {
        try
        {
            Directory.CreateDirectory(AppInfo.DataDir);
            File.WriteAllBytes(FilePath, Protect(Json.O("server", server, "token", token, "username", username).ToString()));
        }
        catch (Exception e) { Log.Error("保存登录状态失败：" + e.Message); }
    }

    public static (string server, string token, string username)? Load()
    {
        try
        {
            if (!File.Exists(FilePath)) return null;
            if (Json.Parse(Unprotect(File.ReadAllBytes(FilePath))) is not JObj o) return null;
            var s = o.Str("server");
            var t = o.Str("token");
            if (s.Length == 0 || t.Length == 0) return null;
            return (s, t, o.Str("username"));
        }
        catch (Exception e)
        {
            Log.Error("读取登录状态失败：" + e.Message);
            return null;
        }
    }

    public static void Clear()
    {
        try { File.Delete(FilePath); }
        catch { }
    }
}
