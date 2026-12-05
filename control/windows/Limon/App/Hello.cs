using Windows.Security.Credentials;
using Windows.Security.Cryptography;
using Windows.Security.Cryptography.Core;

namespace Limon;

/// <summary>
/// Windows Hello 解锁（docs/security.md 2.3）：KeyCredentialManager 在 TPM / Hello 容器里建 RSA 密钥，每次用都要用户验证（PIN、指纹、人脸）。
/// 一个令牌一把密钥（名字带令牌 ID）；公钥（SPKI DER）登记到服务器，解锁时对 limon-unlock-v1|令牌ID|挑战 签名（PKCS#1 v1.5 SHA-256）。
/// </summary>
internal static class Hello
{
    private static string KeyName(string tokenId) => "limon-unlock-" + tokenId;

    public static async Task<bool> Supported()
    {
        try { return await KeyCredentialManager.IsSupportedAsync(); }
        catch (Exception e)
        {
            Log.Info("Windows Hello 不可用：" + e.Message);
            return false;
        }
    }

    private static string StatusText(KeyCredentialStatus s) => s switch
    {
        KeyCredentialStatus.UserCanceled => "已取消",
        KeyCredentialStatus.NotFound => "这台电脑上没有解锁密钥，请在设置里重新开启 Windows Hello 解锁",
        KeyCredentialStatus.UserPrefersPassword => "已改用验证码",
        KeyCredentialStatus.SecurityDeviceLocked => "安全设备已锁定，请稍后再试",
        _ => "Windows Hello 失败（" + s + "）",
    };

    /// <summary>新建（替换）这个令牌的密钥，返回公钥 SPKI DER</summary>
    public static async Task<byte[]> Create(string tokenId)
    {
        var r = await KeyCredentialManager.RequestCreateAsync(KeyName(tokenId), KeyCredentialCreationOption.ReplaceExisting);
        if (r.Status != KeyCredentialStatus.Success) throw new Exception(StatusText(r.Status));
        var pub = r.Credential.RetrievePublicKey(CryptographicPublicKeyBlobType.X509SubjectPublicKeyInfo);
        CryptographicBuffer.CopyToByteArray(pub, out var bytes);
        return bytes;
    }

    /// <summary>用这个令牌的密钥签名（会弹出 Windows Hello 验证）</summary>
    public static async Task<byte[]> Sign(string tokenId, byte[] message)
    {
        var o = await KeyCredentialManager.OpenAsync(KeyName(tokenId));
        if (o.Status != KeyCredentialStatus.Success) throw new Exception(StatusText(o.Status));
        var r = await o.Credential.RequestSignAsync(CryptographicBuffer.CreateFromByteArray(message));
        if (r.Status != KeyCredentialStatus.Success) throw new Exception(StatusText(r.Status));
        CryptographicBuffer.CopyToByteArray(r.Result, out var sig);
        return sig;
    }

    public static async Task Delete(string tokenId)
    {
        try { await KeyCredentialManager.DeleteAsync(KeyName(tokenId)); }
        catch { }
    }
}
