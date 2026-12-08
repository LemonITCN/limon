using System.Runtime.InteropServices;
using Microsoft.Win32;
using Windows.Devices.Geolocation;

namespace Limon;

/// <summary>
/// AI 获取位置（docs/location.md）：服务器经事件流发 location_call，这里用 Windows 定位服务（Geolocator）取一次位置，
/// 结果 POST /api/location/calls/{id}/result。Windows 的反地理编码（MapLocationFinder）要地图服务 Key，不查，只回经纬度。
/// 每个请求独立执行（可以并行），任何异常都回 {ok:false}，不让服务器干等。
/// </summary>
internal sealed class DeviceLocation
{
    private readonly Api api;
    private readonly Dictionary<string, CancellationTokenSource> running = new();

    public DeviceLocation(Api api) { this.api = api; }

    public void OnCall(JObj m)
    {
        var id = m.Str("call_id");
        if (!BrowserText.ValidId(id)) return;
        if (!Settings.Shared.LocationEnabled)
        {
            Post(id, Fail("off", "用户关闭了「允许 AI 获取位置」"));
            return;
        }
        var precise = m.Str("precision") == "precise";
        var cts = new CancellationTokenSource();
        // 总时限含等用户点系统授权框的时间，比服务器给的少 2 秒，保证结果先到
        var totalMs = m.Int("timeout_ms", 90000);
        cts.CancelAfter(Math.Max(5000, totalMs - 2000));
        lock (running) { running[id] = cts; }
        Ui.Run(async () =>
        {
            JObj r;
            try { r = await Locate(precise, cts.Token); }
            catch (Exception e)
            {
                Log.Error("定位出错：" + e);
                r = Fail("unavailable", "暂时定位不到");
            }
            bool cancelled;
            lock (running)
            {
                // 被 location_cancel 取消的请求已从表里删掉，不回结果
                cancelled = !running.Remove(id);
            }
            cts.Dispose();
            if (!cancelled) Post(id, r);
        });
    }

    public void OnCancel(string callId)
    {
        CancellationTokenSource? cts;
        lock (running)
        {
            if (!running.TryGetValue(callId, out cts)) return;
            running.Remove(callId);
        }
        try { cts.Cancel(); } catch (ObjectDisposedException) { }
    }

    /// <summary>退出登录时停掉所有还在等的定位（不回结果）</summary>
    public void CancelAll()
    {
        List<CancellationTokenSource> all;
        lock (running)
        {
            all = running.Values.ToList();
            running.Clear();
        }
        foreach (var c in all) { try { c.Cancel(); } catch (ObjectDisposedException) { } }
    }

    private static async Task<JObj> Locate(bool precise, CancellationToken total)
    {
        // 授权：只在还没决定时系统才会弹框（Windows 11 起桌面应用也会弹）；之前拒绝过直接返回 Denied
        GeolocationAccessStatus access;
        try { access = await Geolocator.RequestAccessAsync().AsTask(total); }
        catch (OperationCanceledException) { return Fail("timeout", "定位超时（可能在室内或信号不好）"); }
        catch (Exception e) when (e is COMException or TypeLoadException or NotSupportedException)
        {
            Log.Info("Windows 定位服务不可用：" + e.Message);
            return Fail("unsupported", "这个客户端不支持定位");
        }
        switch (access)
        {
            case GeolocationAccessStatus.Allowed: break;
            case GeolocationAccessStatus.Denied:
                if (SystemLocationOff()) return Fail("disabled", "设备的系统定位服务没有打开（可以在 Windows 设置 → 隐私和安全性 → 位置 里打开）");
                return Fail("denied", "用户没有允许 Limon 使用位置（可以在 Windows 设置 → 隐私和安全性 → 位置 里打开）");
            default: return Fail("unavailable", "暂时定位不到");
        }

        // 城市级：普通精度，允许 2 分钟内的系统缓存位置；精确：高精度、要新的位置。自己的等待 20 秒
        var geo = new Geolocator { DesiredAccuracy = precise ? PositionAccuracy.High : PositionAccuracy.Default };
        var maxAge = precise ? TimeSpan.Zero : TimeSpan.FromMinutes(2);
        var wait = TimeSpan.FromSeconds(20);
        using var own = CancellationTokenSource.CreateLinkedTokenSource(total);
        own.CancelAfter(wait + TimeSpan.FromSeconds(2));
        Geoposition pos;
        try { pos = await geo.GetGeopositionAsync(maxAge, wait).AsTask(own.Token); }
        catch (OperationCanceledException) { return Fail("timeout", "定位超时（可能在室内或信号不好）"); }
        catch (UnauthorizedAccessException)
        {
            return Fail("denied", "用户没有允许 Limon 使用位置（可以在 Windows 设置 → 隐私和安全性 → 位置 里打开）");
        }
        catch (Exception e)
        {
            Log.Info($"定位失败（{geo.LocationStatus}）：{e.Message}");
            return geo.LocationStatus switch
            {
                PositionStatus.Disabled => SystemLocationOff()
                    ? Fail("disabled", "设备的系统定位服务没有打开（可以在 Windows 设置 → 隐私和安全性 → 位置 里打开）")
                    : Fail("denied", "用户没有允许 Limon 使用位置（可以在 Windows 设置 → 隐私和安全性 → 位置 里打开）"),
                PositionStatus.NotAvailable => Fail("unsupported", "这台电脑没有可用的定位能力"),
                // 超时时 Geolocator 抛的异常 HRESULT 是 0x800705B4（ERROR_TIMEOUT）
                _ when (uint)e.HResult == 0x800705B4 => Fail("timeout", "定位超时（可能在室内或信号不好）"),
                _ => Fail("unavailable", "暂时定位不到"),
            };
        }

        var c = pos.Coordinate;
        var p = c.Point.Position;
        // Windows 不做反地理编码（要地图服务 Key），地址字段留空，服务器会提示模型用经纬度查或问用户
        return Json.O(
            "ok", true,
            "latitude", p.Latitude, "longitude", p.Longitude,
            "accuracy_m", c.Accuracy,
            "coord_system", "WGS-84",
            "timestamp", c.Timestamp.ToUnixTimeMilliseconds(),
            "country", "", "province", "", "city", "", "district", "", "address", "");
    }

    /// <summary>系统定位总开关关着（隐私 → 位置 → 定位服务）：整机的位置权限存成 Deny</summary>
    private static bool SystemLocationOff()
    {
        try
        {
            using var k = Registry.LocalMachine.OpenSubKey(@"SOFTWARE\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\location");
            return k?.GetValue("Value") as string == "Deny";
        }
        catch { return false; }
    }

    private static JObj Fail(string code, string error) => Json.O("ok", false, "code", code, "error", error);

    private void Post(string id, JObj r)
    {
        Ui.Run(async () =>
        {
            try { await api.Post($"/api/location/calls/{id}/result", r); }
            catch (ApiException e) { Log.Error("回传位置结果失败：" + e.Message); }
        });
    }
}
