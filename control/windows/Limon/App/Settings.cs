using System.IO;

namespace Limon;

/// <summary>本机设置（%APPDATA%\Limon\settings.json）：外观、发送快捷键、系统通知、服务器地址历史、上次用的模型与 worker。</summary>
internal sealed class Settings
{
    public static readonly Settings Shared = new();

    private JObj data = new();
    private static string FilePath => IOPath.Combine(AppInfo.DataDir, "settings.json");

    public void Load()
    {
        try
        {
            if (File.Exists(FilePath) && Json.Parse(File.ReadAllText(FilePath)) is JObj o) data = o;
        }
        catch (Exception e) { Log.Error("读取设置失败：" + e.Message); }
    }

    public void Save()
    {
        try
        {
            Directory.CreateDirectory(AppInfo.DataDir);
            var tmp = FilePath + ".tmp";
            File.WriteAllText(tmp, Json.Pretty(data));
            if (File.Exists(FilePath)) File.Delete(FilePath);
            File.Move(tmp, FilePath);
        }
        catch (Exception e) { Log.Error("保存设置失败：" + e.Message); }
    }

    /// <summary>system / light / dark</summary>
    public string Appearance { get => data.Str("appearance", "system"); set { data["appearance"] = value; Save(); } }

    /// <summary>enter（Enter 发送，Shift+Enter 换行）/ ctrl_enter（Ctrl+Enter 发送）</summary>
    public string SendKey { get => data.Str("send_key", "enter"); set { data["send_key"] = value; Save(); } }

    public bool SystemNotifications { get => data.Bool("system_notifications", true); set { data["system_notifications"] = value; Save(); } }

    public bool SidebarCollapsed { get => data.Bool("sidebar_collapsed"); set { data["sidebar_collapsed"] = value; Save(); } }

    /// <summary>最近 5 个服务器地址</summary>
    public List<string> ServerHistory => data.Strs("servers");

    public void RememberServer(string s)
    {
        var list = ServerHistory.Where(x => x != s).ToList();
        list.Insert(0, s);
        data["servers"] = Json.A(list.Take(5));
        Save();
    }

    public string LastUsername { get => data.Str("last_username"); set { data["last_username"] = value; Save(); } }

    /// <summary>上次用的模型（provider_id / model_id）</summary>
    public JObj? LastModel { get => data.Obj("last_model"); set { data["last_model"] = value; Save(); } }

    public List<string> LastWorkers { get => data.Strs("last_workers"); set { data["last_workers"] = Json.A(value); Save(); } }

    public string LastPermission { get => data.Str("last_permission", "full"); set { data["last_permission"] = value; Save(); } }

    /// <summary>本机为某个令牌登记的 Windows Hello 密钥在服务器上的 key_id</summary>
    public string BioKeyId(string tokenId) => data.ObjOrEmpty("bio_keys").Str(tokenId);

    public void SetBioKeyId(string tokenId, string? keyId)
    {
        var o = data.Obj("bio_keys") ?? new JObj();
        if (string.IsNullOrEmpty(keyId)) o.Remove(tokenId);
        else o[tokenId] = keyId;
        data["bio_keys"] = o;
        Save();
    }

    /// <summary>内置浏览器开关（本机，默认打开；改了要报给服务器 PUT /api/me/browser）</summary>
    public bool BrowserEnabled { get => data.Bool("browser_enabled", true); set { data["browser_enabled"] = value; Save(); } }

    /// <summary>允许 AI 获取位置（本机，默认打开；改了要报给服务器 PUT /api/me/location，docs/location.md）</summary>
    public bool LocationEnabled { get => data.Bool("location_enabled", true); set { data["location_enabled"] = value; Save(); } }

    /// <summary>浏览器面板宽度</summary>
    public double BrowserWidth { get => data.Num("browser_width", 560); set { data["browser_width"] = value; Save(); } }

    /// <summary>内置浏览器里「一直允许」的网站（站点名，docs/browser.md 1）</summary>
    public List<string> BrowserSites => data.Strs("browser_sites");

    public void AllowSite(string site)
    {
        var list = BrowserSites;
        if (list.Contains(site)) return;
        list.Add(site);
        data["browser_sites"] = Json.A(list);
        Save();
    }

    public void RemoveSite(string site)
    {
        data["browser_sites"] = Json.A(BrowserSites.Where(s => s != site));
        Save();
    }

    /// <summary>用户选择「跳过」的版本</summary>
    public string SkippedVersion { get => data.Str("skipped_version"); set { data["skipped_version"] = value; Save(); } }
}
