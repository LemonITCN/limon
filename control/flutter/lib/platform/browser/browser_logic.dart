/// 内置浏览器里不依赖 WebView 的规则（docs/browser.md 3）：网址校验、授权用的「网站」、地址栏输入、
/// 工具名 → 注入脚本命令、截图缩放与坐标换算、标签列表文字、逐站授权表。单元测试直接测（对照旧安卓 BrowserLogicTest）。
library;

import 'dart:math' as math;

abstract final class BrowserLogic {
  static const maxTabs = 8;
  static const shotMax = 1280;
  static const permissionWait = Duration(minutes: 5);
  static const dialogWait = Duration(seconds: 60);
  static const loadWait = Duration(seconds: 30);

  /// 只允许 http / https / about:blank
  static bool allowedUrl(String url) {
    final u = url.trim();
    if (u == 'about:blank') return true;
    final i = u.indexOf(':');
    if (i <= 0) return false;
    final scheme = u.substring(0, i).toLowerCase();
    return (scheme == 'http' || scheme == 'https') && host(u).isNotEmpty;
  }

  static String host(String url) {
    final u = Uri.tryParse(url.trim());
    if (u == null) return '';
    try {
      return u.host.toLowerCase();
    } catch (_) {
      return '';
    }
  }

  /// 授权用的「网站」：主机名去掉 www.；about:blank 等没有主机的返回空串（不用授权）
  static String site(String url) {
    var h = host(url);
    while (h.endsWith('.')) {
      h = h.substring(0, h.length - 1);
    }
    return h.startsWith('www.') ? h.substring(4) : h;
  }

  static final _scheme = RegExp(r'^[a-z][a-z0-9+.-]*:');
  static final _hostPort = RegExp(r'^[^/]+:\d+');

  /// 地址栏输入 → 网址：没写协议补 https://。不合法返回 null。
  static String? fromAddressBar(String input) {
    final t = input.trim();
    if (t.isEmpty) return null;
    if (t == 'about:blank') return t;
    final lower = t.toLowerCase();
    if (lower.startsWith('http://') || lower.startsWith('https://')) return allowedUrl(t) ? t : null;
    if (_scheme.hasMatch(lower) && !_hostPort.hasMatch(lower)) return null;
    if (t.contains(RegExp(r'\s'))) return null;
    final u = 'https://$t';
    return allowedUrl(u) ? u : null;
  }

  /// 工具名 → 注入脚本命令名
  static String agentCmd(String tool) => switch (tool) {
        'get_text' => 'text',
        'fill_form' => 'fill',
        'press_key' => 'press',
        _ => tool,
      };

  /// 做完要回快照的写操作
  static const writeTools = {'click', 'type', 'fill_form', 'select', 'press_key', 'hover', 'scroll'};

  /// 只读、直接转给注入脚本的工具
  static const readTools = {'snapshot', 'find', 'get_text', 'console', 'evaluate'};

  /// 截图缩放：长边不超过 [max]，返回 (宽, 高, 缩放比 = 截图像素 / 原图像素)
  static (int, int, double) shotSize(int w, int h, {int max = shotMax}) {
    if (w <= 0 || h <= 0) return (0, 0, 1.0);
    final longSide = math.max(w, h);
    final s = longSide > max ? max / longSide : 1.0;
    return (math.max(1, (w * s).toInt()), math.max(1, (h * s).toInt()), s);
  }

  /// 截图像素 → 页面 CSS 像素：[shotScale] 是截图像素 / 原图像素，[density] 是原图像素 / CSS 像素
  static double shotToCss(double v, double shotScale, double density) => v / (shotScale > 0 ? shotScale : 1.0) / (density > 0 ? density : 1.0);

  /// 标签列表文字：「[编号] 标题 — 网址（当前）」，编号从 1 开始
  static String tabsText(List<(String, String)> tabs, int current) {
    if (tabs.isEmpty) return '没有打开的标签页';
    final out = <String>[];
    for (var i = 0; i < tabs.length; i++) {
      final (title, url) = tabs[i];
      out.add('[${i + 1}] ${title.trim().isEmpty ? '（无标题）' : title} — ${url.trim().isEmpty ? 'about:blank' : url}${i == current ? '（当前）' : ''}');
    }
    return out.join('\n');
  }

  /// 每个工具在「AI 正在操作」条上的说明（没有 summary 时）
  static const titles = {
    'navigate': '打开网页',
    'tabs': '标签页',
    'snapshot': '查看网页',
    'find': '在网页里查找',
    'get_text': '读取网页文字',
    'screenshot': '网页截图',
    'click': '点击网页',
    'type': '在网页输入',
    'fill_form': '填写表单',
    'select': '网页下拉选择',
    'press_key': '网页按键',
    'scroll': '滚动网页',
    'hover': '鼠标悬停',
    'wait_for': '等待网页',
    'evaluate': '在网页执行脚本',
    'console': '网页控制台',
    'dialog': '处理网页弹窗',
  };

  /// 秒数显示：整数不带小数
  static String fmtSeconds(double d) => d == d.roundToDouble() ? d.round().toString() : d.toStringAsFixed(1);
}

/// 逐站授权的选项
enum Grant { once, session, always, deny }

/// 授权表：「一直允许」存本机（由外部持久化，[always] 每次现取），「本会话」按 session_id 存内存，
/// 「仅这次」只在当前这一步（browser_call）内有效，用户自己在地址栏打开的网站本次运行期间对所有会话都算已授权。
class SiteGrants {
  final Iterable<String> Function() always;
  SiteGrants(this.always);

  final Map<String, Set<String>> _session = {};
  final Set<String> _call = {};
  final Set<String> _user = {};

  bool allowed(String? sessionId, String site) {
    if (site.isEmpty) return true;
    if (always().contains(site) || _user.contains(site)) return true;
    if (_session[sessionId ?? '']?.contains(site) ?? false) return true;
    return _call.contains(site);
  }

  void grantCall(String site) {
    if (site.isNotEmpty) _call.add(site);
  }

  /// 一步做完：「仅这次」的授权作废
  void endCall() => _call.clear();

  void grantSession(String? sessionId, String site) {
    if (site.isNotEmpty) (_session[sessionId ?? ''] ??= {}).add(site);
  }

  void grantUser(String site) {
    if (site.isNotEmpty) _user.add(site);
  }

  void clear() {
    _user.clear();
    _session.clear();
    _call.clear();
  }
}
