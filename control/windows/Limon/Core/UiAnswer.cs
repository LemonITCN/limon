namespace Limon;

/// <summary>
/// 交互组件作答（docs/ui-components.md、docs/renderer.md）：渲染器 post {type: "uiAnswer", id, value}，
/// 宿主调 POST /api/sessions/{sid}/ui/{id}/answer，请求体 {value}（value 原样转发）。纯逻辑，单元测试覆盖。
/// 组件消息本身（Message.ui、用户消息上的 Message.ui_answer）客户端不解析：消息一直以原始 JSON（JObj）保存并原样交给渲染器。
/// </summary>
internal static class UiAnswer
{
    /// <summary>从渲染器消息里取组件 ID 与作答内容；不是 uiAnswer、或 ID 不合规（只允许字母数字、下划线、连字符，防止拼进路径）时返回 null</summary>
    public static (string id, object? value)? Parse(JObj m)
    {
        if (m.Str("type") != "uiAnswer") return null;
        var id = m.Str("id");
        if (!ValidId(id)) return null;
        return (id, m["value"]);
    }

    public static bool ValidId(string id) => id.Length is > 0 and <= 128 && id.All(c => c is >= 'a' and <= 'z' or >= 'A' and <= 'Z' or >= '0' and <= '9' or '_' or '-');

    public static string Path(string sessionId, string id) => $"/api/sessions/{Uri.EscapeDataString(sessionId)}/ui/{id}/answer";

    public static JObj Body(object? value) => Json.O("value", value);

    /// <summary>
    /// 作答失败时显示在组件下方的原因：服务器给的原因原样用（如「已经作答过」）；内核没认出来的网络错误（「网络错误：error sending request …」带整串地址）
    /// 换成一句人话，原文只进日志
    /// </summary>
    public static string FailReason(string code, string message)
    {
        if (code == "network" && (message.Length == 0 || message.StartsWith("网络错误：", StringComparison.Ordinal))) return "网络出错，没有提交成功，请稍后再试";
        return message.Length > 0 ? message : "提交失败，请稍后再试";
    }
}
