/// 设置（docs/ui.md 3.9、6.3）：手机为一列分组；宽屏左边栏目、右边内容（分栏）。
/// 账号与改密码；安全（两步验证启用流程、验证时机、进入 App 的验证方式、离开多久重新验证、登录的设备）；
/// 智能体、Skills、记忆、指令、MCP 插件；内置浏览器（已允许的网站、已保存的网站密码）与定位开关；通知；外观；关于；退出登录。
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:qr/qr.dart';

import '../models/models.dart';
import '../platform/update_status.dart';
import '../state/app_state.dart';
import '../state/scope.dart';
import '../state/storage.dart';
import '../ui/adaptive_shell.dart';
import '../ui/widgets.dart';
import 'agents_page.dart';
import 'kit.dart';
import 'memory_page.dart';
import 'skills_page.dart';
import 'workers_page.dart';

/// 设置页里要由平台能力（第 4 阶段）提供的部分。没接上时对应项置灰或不显示。
abstract final class SettingsHooks {
  /// 这台设备能不能用生物识别解锁
  static bool Function()? biometricAvailable;

  /// 生物识别的名字（Face ID / 触控 ID / 指纹 / Windows Hello）
  static String biometricName = '生物识别';

  /// 切换「进入 App 的验证方式」：生成 / 删除本机密钥并调 PUT /api/me/security；返回出错文字
  static Future<String?> Function(BuildContext context, String method)? setLaunchMethod;

  /// 检查更新（桌面、安卓）
  static Future<void> Function(BuildContext context)? checkUpdate;

  /// 「软件更新」里的主按钮：下载 / 立即更新 / 看进度
  static Future<void> Function(BuildContext context)? updateAction;

  /// 更新状态（没接上时为空：不显示软件更新的状态）
  static UpdateStatus? updateStatus;

  /// 清除内置浏览器数据（Cookie、缓存、登录状态）
  static Future<void> Function()? clearBrowserData;

  /// 内置浏览器开关改了（第 4 阶段在这里上报 PUT /api/me/browser 并启停浏览器）
  static void Function(bool enabled)? browserEnabledChanged;

  /// 这台设备能不能用内置浏览器（不支持时开关置灰）
  static bool browserSupported = true;

  /// 系统通知开关改了（打开时请求系统权限）
  static void Function(bool enabled)? systemNotifyChanged;
}

class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key});

  @override
  Widget build(BuildContext context) => SubNavigator(root: (_) => const SettingsHome());
}

/// 宽屏分栏的栏目
enum SettingsSection {
  account('账号与安全', LucideIcons.userRound),
  agents('智能体', LIcons.bot),
  skills('Skills', LIcons.sparkles),
  memory('记忆', LIcons.brain),
  instructions('指令', LIcons.fileText),
  mcp('MCP 插件', LIcons.puzzle),
  browser('浏览器与位置', LIcons.globe),
  notify('通知', LIcons.bell),
  appearance('外观', LIcons.system),
  about('关于', LIcons.info);

  final String label;
  final IconData icon;
  const SettingsSection(this.label, this.icon);
}

class SettingsHome extends StatefulWidget {
  /// 宽屏一开始显示的栏目（测试用）
  final SettingsSection initial;

  /// 宽屏右栏的内容（测试用：替换成不联网的页面）
  final Widget Function(SettingsSection section)? sectionBuilder;
  const SettingsHome({super.key, this.initial = SettingsSection.account, this.sectionBuilder});

  /// 用户正在看的栏目（手机上进了哪个二级页、宽屏点了哪一栏）。
  /// 窗口在手机宽度与宽屏之间切换时，新布局按它打开同一个栏目。
  static SettingsSection? openSection;

  @override
  State<SettingsHome> createState() => _SettingsHomeState();
}

class _SettingsHomeState extends State<SettingsHome> {
  late SettingsSection _section = SettingsHome.openSection ?? widget.initial;

  @override
  void initState() {
    super.initState();
    final app = Scope.read<AppState>(context);
    if (app.client != null) unawaited(app.refreshMe());
  }

  @override
  Widget build(BuildContext context) {
    final shell = ShellScope.of(context);
    return LayoutBuilder(builder: (context, cons) {
      if (shell.phone || cons.maxWidth < 720) return const _PhoneSettings();
      final c = context.lc;
      return Row(children: [
        SizedBox(
          width: 230,
          child: ColoredBox(
            color: c.bg,
            child: Column(children: [
              LTopBar(titleText: '设置', leftInset: shell.mainLeftInset, leading: shell.leading(context)),
              Expanded(
                child: ListView(padding: const EdgeInsets.fromLTRB(8, 4, 8, 12), children: [
                  for (final s in SettingsSection.values) _SectionRow(section: s, selected: s == _section, onTap: () => setState(() => _section = SettingsHome.openSection = s)),
                ]),
              ),
            ]),
          ),
        ),
        VerticalDivider(width: 1, color: c.divider),
        Expanded(
          child: ShellScope(
            info: ShellInfo(width: cons.maxWidth - 231, phone: false, sidebarDocked: true),
            child: KeyedSubtree(
              key: ValueKey(_section),
              child: SubNavigator(root: (_) => widget.sectionBuilder?.call(_section) ?? sectionPage(_section)),
            ),
          ),
        ),
      ]);
    });
  }

  static Widget sectionPage(SettingsSection s) => switch (s) {
        SettingsSection.account => const SubPage(title: '账号与安全', children: [AccountGroup(), SecurityGroup(), LogoutGroup()]),
        SettingsSection.agents => const AgentsView(),
        SettingsSection.skills => const SkillsView(),
        SettingsSection.memory => const MemoriesView(),
        SettingsSection.instructions => const InstructionsView(),
        SettingsSection.mcp => const MyMcpView(),
        SettingsSection.browser => const SubPage(title: '浏览器与位置', children: [BrowserGroup(), CredentialsGroup(), LocationGroup()]),
        SettingsSection.notify => const SubPage(title: '通知', children: [NotifyGroup()]),
        SettingsSection.appearance => const SubPage(title: '外观', children: [AppearanceGroup()]),
        SettingsSection.about => const SubPage(title: '关于', children: [AboutGroup()]),
      };
}

class _SectionRow extends StatelessWidget {
  final SettingsSection section;
  final bool selected;
  final VoidCallback onTap;
  const _SectionRow({required this.section, required this.selected, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    return Pressable(
      onTap: onTap,
      builder: (context, hovered, pressed) => Container(
        height: c.desktop ? 32 : 40,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
          color: selected ? (c.dark ? c.hover : const Color(0xFFE9EBEE)) : (hovered || pressed ? c.hover.withValues(alpha: 0.7) : Colors.transparent),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Row(children: [
          Icon(section.icon, size: c.desktop ? 16 : 18, color: selected ? c.text : c.text2),
          const SizedBox(width: 10),
          Expanded(child: Text(section.label, style: TextStyle(fontSize: c.body, color: c.text, fontWeight: selected ? FontWeight.w500 : FontWeight.w400))),
        ]),
      ),
    );
  }
}

/// 手机：顶部账号卡片 + 分组入口，每个入口进二级页（同 LemonGalaxy 设置首页）
class _SectionRoute extends MaterialPageRoute<void> {
  final bool instant;
  _SectionRoute({required super.builder, this.instant = false});

  @override
  Duration get transitionDuration => instant ? Duration.zero : super.transitionDuration;
}

class _PhoneSettings extends StatefulWidget {
  const _PhoneSettings();

  @override
  State<_PhoneSettings> createState() => _PhoneSettingsState();
}

class _PhoneSettingsState extends State<_PhoneSettings> {
  @override
  void initState() {
    super.initState();
    // 从宽屏切过来时正停在设置的某一栏：直接打开那一栏
    final s = SettingsHome.openSection;
    if (s != null && Scope.read<AppState>(context).destination == Destination.settings) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _open(s, instant: true);
      });
    }
  }

  void _open(SettingsSection s, {bool instant = false}) {
    SettingsHome.openSection = s;
    final nav = Navigator.of(context);
    nav.push(_SectionRoute(builder: (ctx) => Material(color: ctx.lc.bg, child: _SettingsHomeState.sectionPage(s)), instant: instant)).then((_) {
      // 手机外壳因为拉宽被拆掉时不清：宽屏要接着显示这一栏
      if (mounted && SettingsHome.openSection == s) SettingsHome.openSection = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final app = Scope.of<AppState>(context);
    void open(SettingsSection s) => _open(s);
    final online = app.workers.where((w) => w.online).length;
    final upd = SettingsHooks.updateStatus;
    return SubPage(title: '设置', children: [
      _AccountCard(onTap: () => open(SettingsSection.account)),
      LGroup(children: [
        LRow(icon: LIcons.bot, tile: const Color(0xFF5B5BD6), title: '智能体', chevron: true, onTap: () => open(SettingsSection.agents)),
        LRow(icon: LIcons.sparkles, tile: const Color(0xFFE0A800), title: 'Skills', chevron: true, onTap: () => open(SettingsSection.skills)),
        LRow(icon: LIcons.brain, tile: const Color(0xFFE5488A), title: '记忆', chevron: true, onTap: () => open(SettingsSection.memory)),
        LRow(icon: LIcons.fileText, tile: const Color(0xFF14A3A3), title: '指令', chevron: true, onTap: () => open(SettingsSection.instructions)),
      ]),
      LGroup(children: [
        LRow(
          icon: LIcons.worker,
          tile: const Color(0xFF2A62D6),
          title: 'Worker',
          value: app.workers.isEmpty ? null : '$online / ${app.workers.length} 在线',
          chevron: true,
          onTap: () => pushSub(context, (_) => const WorkerListView()),
        ),
        LRow(icon: LIcons.puzzle, tile: const Color(0xFF9B51E0), title: 'MCP 插件', chevron: true, onTap: () => open(SettingsSection.mcp)),
        LRow(icon: LIcons.globe, tile: const Color(0xFF3DB83A), title: '浏览器与位置', chevron: true, onTap: () => open(SettingsSection.browser)),
      ]),
      LGroup(children: [
        LRow(icon: LIcons.bell, tile: const Color(0xFFE5484D), title: '通知', chevron: true, onTap: () => open(SettingsSection.notify)),
        LRow(icon: LIcons.system, tile: const Color(0xFF6B7280), title: '外观', value: app.theme.label, chevron: true, onTap: () => open(SettingsSection.appearance)),
      ]),
      LGroup(children: [
        upd == null
            ? LRow(icon: LIcons.info, tile: const Color(0xFF8A9099), title: '关于 Limon', value: app.appVersion, chevron: true, onTap: () => open(SettingsSection.about))
            : ListenableBuilder(
                listenable: upd,
                builder: (context, _) => LRow(
                  icon: LIcons.info,
                  tile: const Color(0xFF8A9099),
                  title: '关于 Limon',
                  value: app.appVersion,
                  dot: upd.hasUpdate,
                  chevron: true,
                  onTap: () => open(SettingsSection.about),
                ),
              ),
      ]),
      // 页底的柠檬宝宝与版本号
      Padding(
        padding: const EdgeInsets.only(top: 4),
        child: Column(children: [
          const Opacity(opacity: 0.85, child: Mascot(size: 36)),
          const SizedBox(height: 6),
          Text('Limon ${app.appVersion}', style: TextStyle(fontSize: context.lc.small, color: context.lc.text2)),
        ]),
      ),
    ]);
  }
}

/// 设置首页顶部的账号卡片：头像（首字）、显示名、用户名与服务器
class _AccountCard extends StatelessWidget {
  final VoidCallback onTap;
  const _AccountCard({required this.onTap});

  @override
  Widget build(BuildContext context) {
    final app = Scope.of<AppState>(context);
    final c = context.lc;
    final u = app.me?.user;
    final name = u?.name ?? '';
    final server = app.client?.addr.display ?? '';
    final initial = name.isEmpty ? '?' : String.fromCharCodes(name.runes.take(1)).toUpperCase();
    return Pressable(
      onTap: onTap,
      builder: (context, hovered, pressed) => AnimatedContainer(
        duration: const Duration(milliseconds: 120),
        padding: const EdgeInsets.fromLTRB(14, 14, 12, 14),
        decoration: BoxDecoration(
          color: pressed || hovered ? c.hover : (c.dark ? c.bg2 : c.bg),
          borderRadius: BorderRadius.circular(LimonRadius.card),
          border: Border.all(color: c.divider),
        ),
        child: Row(children: [
          Container(
            width: 56,
            height: 56,
            alignment: Alignment.center,
            decoration: const BoxDecoration(
              shape: BoxShape.circle,
              gradient: LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: [Color(0xFFFFE73C), Color(0xFFF5A524)]),
            ),
            child: Text(initial, style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w700, color: Color(0xFF1F2328))),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: c.body + 2, fontWeight: FontWeight.w600, color: c.text)),
              const SizedBox(height: 3),
              Text(u?.username ?? '', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: c.small + 0.5, color: c.text2)),
              if (server.isNotEmpty)
                Text(server, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: c.small, color: c.text2, fontFamily: monoFont, fontFamilyFallback: c.monoFallback)),
            ]),
          ),
          Icon(LIcons.chevronRight, size: 16, color: c.text2),
        ]),
      ),
    );
  }
}

// ---------------- 账号 ----------------

class AccountGroup extends StatelessWidget {
  const AccountGroup({super.key});

  @override
  Widget build(BuildContext context) {
    final app = Scope.of<AppState>(context);
    final u = app.me?.user;
    return LGroup(title: '账号', children: [
      LRow(
        icon: LIcons.user,
        title: u?.name ?? '',
        subtitle: [u?.username ?? '', u?.email ?? ''].where((e) => e.isNotEmpty).join(' · '),
        chevron: true,
        onTap: () => openEditor<void>(context, (_) => const AccountEditor(), width: 460),
      ),
      LRow(icon: LIcons.key, title: '修改密码', chevron: true, onTap: () => openEditor<void>(context, (_) => const PasswordEditor(), width: 460)),
    ]);
  }
}

class AccountEditor extends StatefulWidget {
  const AccountEditor({super.key});

  @override
  State<AccountEditor> createState() => _AccountEditorState();
}

class _AccountEditorState extends State<AccountEditor> {
  late final AppState app = Scope.read<AppState>(context);
  late final _name = TextEditingController(text: app.me?.user.displayName ?? '');
  late final _email = TextEditingController(text: app.me?.user.email ?? '');
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    _email.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await app.client!.patch('/api/me', {'display_name': _name.text.trim(), 'email': _email.text.trim()});
      await app.refreshMe();
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted) setState(() => _error = errText(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => EditorFrame(title: '账号', saving: _busy, onSave: _save, maxWidth: 460, children: [
        Field('用户名', child: LTextField(controller: TextEditingController(text: app.me?.user.username ?? ''), enabled: false)),
        Field('显示名', child: LTextField(controller: _name, placeholder: '显示名')),
        Field('邮箱', child: LTextField(controller: _email, placeholder: '用于接收邮件通知', keyboardType: TextInputType.emailAddress)),
        if (_error != null) ErrorBar(_error!),
      ]);
}

class PasswordEditor extends StatefulWidget {
  const PasswordEditor({super.key});

  @override
  State<PasswordEditor> createState() => _PasswordEditorState();
}

class _PasswordEditorState extends State<PasswordEditor> {
  final _old = TextEditingController();
  final _new = TextEditingController();
  final _again = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _old.dispose();
    _new.dispose();
    _again.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    String? err;
    if (_old.text.isEmpty || _new.text.isEmpty) {
      err = '请填写当前密码和新密码';
    } else if (_new.text.length < 10) {
      err = '新密码至少 10 位';
    } else if (_new.text != _again.text) {
      err = '两次输入的新密码不一致';
    }
    if (err != null) {
      setState(() => _error = err);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final app = Scope.read<AppState>(context);
    try {
      await app.changePassword(_old.text, _new.text);
      if (mounted) Navigator.pop(context);
      app.showToast('密码已修改');
    } catch (e) {
      if (mounted) setState(() => _error = errText(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => EditorFrame(title: '修改密码', saving: _busy, onSave: _save, maxWidth: 460, children: [
        LTextField(controller: _old, label: '当前密码', obscure: true, autofillHints: const [AutofillHints.password]),
        LTextField(controller: _new, label: '新密码', placeholder: '至少 10 位', obscure: true, autofillHints: const [AutofillHints.newPassword]),
        LTextField(controller: _again, label: '再输一次', obscure: true, onSubmitted: (_) => _save()),
        if (_error != null) ErrorBar(_error!),
      ]);
}

// ---------------- 安全 ----------------

class SecurityGroup extends StatefulWidget {
  const SecurityGroup({super.key});

  @override
  State<SecurityGroup> createState() => _SecurityGroupState();
}

class _SecurityGroupState extends State<SecurityGroup> {
  bool _busy = false;

  Future<void> _put({String? mode, String? method, int? lockAfter}) async {
    final app = Scope.read<AppState>(context);
    final s = app.me?.security;
    if (s == null || app.client == null) return;
    setState(() => _busy = true);
    try {
      await app.client!.put('/api/me/security', {
        'twofa_mode': mode ?? s.twofaMode,
        'launch_method': method ?? s.launchMethod,
        'lock_after_s': lockAfter ?? s.lockAfterS,
      });
      await app.refreshMe();
    } catch (e) {
      app.showToast(errText(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _setMethod(String m) async {
    final app = Scope.read<AppState>(context);
    final hook = SettingsHooks.setLaunchMethod;
    if (hook == null) return _put(method: m);
    setState(() => _busy = true);
    final err = await hook(context, m);
    if (err != null) app.showToast(err);
    await app.refreshMe();
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _setup() async {
    await openEditor<void>(context, (_) => const TotpSetupEditor(), width: 480, dismissible: false);
    if (mounted) await Scope.read<AppState>(context).refreshMe();
  }

  Future<void> _disable() async {
    await openEditor<void>(context, (_) => const TotpDisableEditor(), width: 460);
    if (mounted) await Scope.read<AppState>(context).refreshMe();
  }

  @override
  Widget build(BuildContext context) {
    final app = Scope.of<AppState>(context);
    final s = app.me?.security ?? const SecurityInfo();
    final bioOk = SettingsHooks.biometricAvailable?.call() ?? false;
    return LGroup(title: '安全', children: [
      LRow(
        icon: LIcons.shield,
        title: '两步验证',
        subtitle: s.totpEnabled ? '已启用' : '未启用',
        trailing: s.totpEnabled ? LButton('停用', kind: LButtonKind.danger, onPressed: _disable) : LButton.primary('启用', onPressed: _setup),
      ),
      LRow(
        icon: LIcons.lock,
        title: '验证时机',
        info: const InfoTip('登录时：只在登录时要验证码。每次进入 App：每次打开、离开一段时间回来都要验证。需要先启用两步验证。'),
        trailing: LSelect<String>(
          title: '验证时机',
          items: const [('off', '关闭'), ('login', '登录时'), ('launch', '每次进入 App')],
          value: s.twofaMode,
          onChanged: s.totpEnabled && !_busy ? (v) => _put(mode: v) : null,
        ),
      ),
      if (s.twofaMode == 'launch') ...[
        LRow(
          icon: LucideIcons.fingerprint,
          title: '进入 App 的验证方式',
          info: bioOk ? null : const InfoTip('这台设备现在不能用生物识别解锁，只能用验证码。'),
          trailing: LSelect<String>(
            title: '验证方式',
            items: [('totp', '验证码'), ('biometric', SettingsHooks.biometricName)],
            disabled: bioOk ? const {} : const {'biometric'},
            value: s.launchMethod,
            onChanged: _busy ? null : _setMethod,
          ),
        ),
        LRow(
          icon: LIcons.clock,
          title: '离开多久后要重新验证',
          trailing: LSelect<int>(
            title: '离开多久后要重新验证',
            items: const [(60, '1 分钟'), (300, '5 分钟'), (900, '15 分钟'), (3600, '60 分钟')],
            value: s.lockAfterS,
            onChanged: _busy ? null : (v) => _put(lockAfter: v),
          ),
        ),
      ],
      LRow(icon: LucideIcons.smartphone, title: '登录的设备', chevron: true, onTap: () => pushSub(context, (_) => const DevicesView())),
    ]);
  }
}

/// 二维码（白底黑块，扫码 App 都认）
class QrView extends StatelessWidget {
  final String data;
  final double size;
  const QrView(this.data, {super.key, this.size = 200});

  @override
  Widget build(BuildContext context) {
    QrImage? img;
    try {
      img = QrImage(QrCode(payload: QrPayload.fromString(data), errorCorrectLevel: QrErrorCorrectLevel.medium));
    } catch (_) {}
    return Container(
      width: size + 20,
      height: size + 20,
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(LimonRadius.card)),
      child: img == null ? null : CustomPaint(painter: _QrPainter(img)),
    );
  }
}

class _QrPainter extends CustomPainter {
  final QrImage img;
  _QrPainter(this.img);

  @override
  void paint(Canvas canvas, Size size) {
    final n = img.moduleCount;
    final cell = size.width / n;
    final p = Paint()
      ..color = const Color(0xFF000000)
      ..isAntiAlias = false;
    for (var y = 0; y < n; y++) {
      for (var x = 0; x < n; x++) {
        if (img.isDark(y, x)) canvas.drawRect(Rect.fromLTWH(x * cell, y * cell, cell + 0.5, cell + 0.5), p);
      }
    }
  }

  @override
  bool shouldRepaint(_QrPainter old) => old.img != img;
}

/// 启用两步验证：二维码 + 密钥 → 验证码 → 10 个恢复码「我已保存」
class TotpSetupEditor extends StatefulWidget {
  /// 测试用：直接给密钥 / 恢复码，不联网
  final String? secret;
  final String? otpauthUrl;
  final List<String>? recoveryCodes;
  const TotpSetupEditor({super.key, this.secret, this.otpauthUrl, this.recoveryCodes});

  @override
  State<TotpSetupEditor> createState() => _TotpSetupEditorState();
}

class _TotpSetupEditorState extends State<TotpSetupEditor> {
  late String _secret = widget.secret ?? '';
  late String _url = widget.otpauthUrl ?? '';
  late List<String> _codes = widget.recoveryCodes ?? [];
  final _code = TextEditingController();
  bool _busy = false;
  String? _error;

  AppState get app => Scope.read<AppState>(context);

  @override
  void initState() {
    super.initState();
    if (widget.secret == null && widget.recoveryCodes == null) _start();
  }

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  Future<void> _start() async {
    try {
      final r = jMap(await app.client!.post('/api/me/totp/setup'));
      if (!mounted) return;
      setState(() {
        _secret = jStr(r['secret']);
        _url = jStr(r['otpauth_url']);
      });
    } catch (e) {
      if (mounted) setState(() => _error = errText(e));
    }
  }

  Future<void> _enable(String code) async {
    if (_busy || code.length != 6) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final r = jMap(await app.client!.post('/api/me/totp/enable', {'code': code}));
      if (mounted) setState(() => _codes = jStrList(r['recovery_codes']).toList());
    } catch (e) {
      _code.clear();
      if (mounted) setState(() => _error = errText(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _copy(String s) {
    Clipboard.setData(ClipboardData(text: s));
    app.showToast('已复制');
  }

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    final done = _codes.isNotEmpty;
    final mono = TextStyle(fontFamily: monoFont, fontFamilyFallback: c.monoFallback, fontSize: c.body + 1, color: c.text);
    return EditorFrame(
      title: '启用两步验证',
      cancelLabel: done ? null : '取消',
      maxWidth: 420,
      children: [
        if (!done) ...[
          Text('用两步验证 App（如 Google Authenticator、1Password）扫描二维码，或手动输入密钥。', textAlign: TextAlign.center, style: TextStyle(fontSize: c.body, color: c.text2)),
          Center(child: _url.isEmpty ? const SizedBox(height: 220, child: Center(child: LSpinner(size: 20))) : QrView(_url)),
          if (_secret.isNotEmpty)
            Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              Flexible(child: SelectableText(_secret, textAlign: TextAlign.center, style: mono)),
              LIconButton(LIcons.copy, tooltip: '复制密钥', onPressed: () => _copy(_secret)),
            ]),
          CodeInput(controller: _code, enabled: !_busy, onCompleted: _enable),
          LButton.primary('启用', large: true, expand: true, loading: _busy, onPressed: () => _enable(_code.text)),
        ] else ...[
          Text('请保存这 10 个恢复码。手机丢了时可以用它们登录，每个只能用一次。', textAlign: TextAlign.center, style: TextStyle(fontSize: c.body, color: c.text2)),
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(color: c.bg2, borderRadius: BorderRadius.circular(LimonRadius.card), border: Border.all(color: c.divider)),
            child: GridView.count(
              crossAxisCount: 2,
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              childAspectRatio: 5,
              children: [for (final code in _codes) Center(child: SelectableText(code, style: mono))],
            ),
          ),
          LButton('复制全部', icon: LIcons.copy, expand: true, onPressed: () => _copy(_codes.join('\n'))),
          LButton.primary('我已保存', large: true, expand: true, onPressed: () => Navigator.pop(context)),
        ],
        if (_error != null) ErrorBar(_error!),
      ],
    );
  }
}

class TotpDisableEditor extends StatefulWidget {
  const TotpDisableEditor({super.key});

  @override
  State<TotpDisableEditor> createState() => _TotpDisableEditorState();
}

class _TotpDisableEditorState extends State<TotpDisableEditor> {
  final _password = TextEditingController();
  final _code = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _password.dispose();
    _code.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final app = Scope.read<AppState>(context);
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await app.client!.post('/api/me/totp/disable', {'password': _password.text, 'code': _code.text.trim()});
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted) setState(() => _error = errText(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    return EditorFrame(title: '停用两步验证', maxWidth: 420, children: [
      Text('停用后登录只需要密码，「每次进入 App」验证也会关闭。', style: TextStyle(fontSize: c.body, color: c.text2)),
      LTextField(controller: _password, label: '密码', obscure: true),
      LTextField(controller: _code, label: '验证码', placeholder: '6 位验证码或恢复码', onSubmitted: (_) => _submit()),
      if (_error != null) ErrorBar(_error!),
      LButton('停用两步验证', kind: LButtonKind.danger, expand: true, loading: _busy, onPressed: _submit),
    ]);
  }
}

/// 登录的设备：本机标注，其他可注销
class DevicesView extends StatefulWidget {
  final List<TokenInfo>? initial;
  const DevicesView({super.key, this.initial});

  @override
  State<DevicesView> createState() => _DevicesViewState();
}

class _DevicesViewState extends State<DevicesView> {
  late List<TokenInfo> _list = widget.initial ?? [];
  late bool _loading = widget.initial == null;

  AppState get app => Scope.read<AppState>(context);

  @override
  void initState() {
    super.initState();
    if (widget.initial == null) _load();
  }

  Future<void> _load() async {
    try {
      final raw = await app.client?.get('/api/me/tokens');
      _list = raw is List ? [for (final e in raw) if (e is Map) TokenInfo.fromJson(e.cast<String, dynamic>())] : [];
      _list.sort((a, b) => a.current != b.current ? (a.current ? -1 : 1) : b.lastSeen.compareTo(a.lastSeen));
    } catch (e) {
      app.showToast(errText(e));
    }
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _revoke(TokenInfo t) async {
    final ok = await confirmDialog(context, title: '注销设备', message: '「${t.deviceName.isEmpty ? t.platform : t.deviceName}」需要重新登录。', confirmLabel: '注销', danger: true);
    if (!ok) return;
    try {
      await app.client!.delete('/api/me/tokens/${t.id}');
      await _load();
    } catch (e) {
      app.showToast(errText(e));
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    return SubPage(title: '登录的设备', onRefresh: _load, children: [
      LGroup(children: [
        if (_list.isEmpty) MutedRow(_loading ? '正在加载…' : '没有登录的设备'),
        for (final t in _list)
          LRow(
            icon: t.mobile ? LucideIcons.smartphone : LIcons.laptop,
            title: t.deviceName.isEmpty ? t.platform : t.deviceName,
            subtitle: [t.platform, t.lastIp, fmtDateTime(t.lastSeen)].where((e) => e.isNotEmpty).join(' · '),
            trailing: t.current ? LTag('本机', color: c.accent) : LButton('注销', kind: LButtonKind.ghost, onPressed: () => _revoke(t)),
          ),
      ]),
    ]);
  }
}

// ---------------- 内置浏览器、网站密码、定位 ----------------

class BrowserGroup extends StatefulWidget {
  const BrowserGroup({super.key});

  @override
  State<BrowserGroup> createState() => _BrowserGroupState();
}

class _BrowserGroupState extends State<BrowserGroup> {
  Future<void> _clear() async {
    final ok = await confirmDialog(context, title: '清除内置浏览器数据', message: 'Cookie、缓存和网站登录状态都会被清除。', confirmLabel: '清除', danger: true);
    if (!ok || !mounted) return;
    final app = Scope.read<AppState>(context);
    await SettingsHooks.clearBrowserData?.call();
    app.showToast('已清除内置浏览器数据');
  }

  @override
  Widget build(BuildContext context) {
    final app = Scope.of<AppState>(context);
    final prefs = app.prefs;
    final sites = prefs.browserAlwaysSites;
    return LGroup(title: '内置浏览器', children: [
      LSwitchRow(
        icon: LIcons.globe,
        title: '内置浏览器',
        info: SettingsHooks.browserSupported
            ? '打开后，AI 可以在这台设备的内置浏览器里打开网页、查看和操作，你能看着它操作并随时接管或停止。每台设备单独设置。'
            : '这台设备暂不支持内置浏览器。',
        value: SettingsHooks.browserSupported && prefs.browserEnabled,
        onChanged: !SettingsHooks.browserSupported ? null : (v) {
          setState(() => prefs.browserEnabled = v);
          SettingsHooks.browserEnabledChanged?.call(v);
        },
      ),
      LRow(
        icon: LIcons.shield,
        title: '已允许的网站',
        value: sites.isEmpty ? null : '${sites.length} 个',
        chevron: true,
        onTap: () async {
          await pushSub(context, (_) => const BrowserSitesView());
          if (mounted) setState(() {});
        },
      ),
      if (SettingsHooks.clearBrowserData != null) LRow(icon: LIcons.delete, title: '清除内置浏览器数据', danger: true, onTap: _clear),
    ]);
  }
}

/// 内置浏览器「一直允许」的网站：查看、删除
class BrowserSitesView extends StatefulWidget {
  const BrowserSitesView({super.key});

  @override
  State<BrowserSitesView> createState() => _BrowserSitesViewState();
}

class _BrowserSitesViewState extends State<BrowserSitesView> {
  @override
  Widget build(BuildContext context) {
    final prefs = Scope.of<AppState>(context).prefs;
    final sites = prefs.browserAlwaysSites;
    if (sites.isEmpty) return const SubPage(title: '已允许的网站', body: EmptyView(icon: LIcons.shield, title: '没有一直允许的网站'));
    return SubPage(title: '已允许的网站', children: [
      LGroup(children: [
        for (final s in sites)
          LRow(
            icon: LIcons.globe,
            title: s,
            trailing: LIconButton(LIcons.delete, tooltip: '删除', onPressed: () => setState(() => prefs.browserAlwaysSites = sites.where((e) => e != s).toList())),
          ),
      ]),
    ]);
  }
}

class CredentialsGroup extends StatelessWidget {
  const CredentialsGroup({super.key});

  @override
  Widget build(BuildContext context) => LGroup(title: '网站密码', children: [
        LRow(
          icon: LIcons.key,
          title: '已保存的网站密码',
          info: const InfoTip('Worker 内置浏览器「填写登录信息」时保存的账号，存在服务器上，密码不会显示。'),
          chevron: true,
          onTap: () => pushSub(context, (_) => const CredentialsView()),
        ),
      ]);
}

/// 已保存的网站密码（GET /api/me/credentials，不含密码）：查看、删除
class CredentialsView extends StatefulWidget {
  final List<SavedCredential>? initial;
  const CredentialsView({super.key, this.initial});

  @override
  State<CredentialsView> createState() => _CredentialsViewState();
}

class _CredentialsViewState extends State<CredentialsView> {
  late List<SavedCredential> _list = widget.initial ?? [];
  late bool _loading = widget.initial == null;

  AppState get app => Scope.read<AppState>(context);

  @override
  void initState() {
    super.initState();
    if (widget.initial == null) _load();
  }

  Future<void> _load() async {
    try {
      final raw = await app.client?.get('/api/me/credentials');
      _list = raw is List ? [for (final e in raw) if (e is Map) SavedCredential.fromJson(e.cast<String, dynamic>())] : [];
    } catch (e) {
      app.showToast(errText(e));
    }
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _delete(SavedCredential c) async {
    final ok = await confirmDialog(context, title: '删除保存的密码', message: '删除后，下次登录「${c.origin}」需要重新填写。', confirmLabel: '删除', danger: true);
    if (!ok) return;
    try {
      await app.client!.delete('/api/me/credentials/${Uri.encodeComponent(c.id)}');
      await _load();
    } catch (e) {
      app.showToast(errText(e));
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_list.isEmpty) {
      return SubPage(title: '已保存的网站密码', body: _loading ? const LoadingView() : const EmptyView(icon: LIcons.key, title: '没有保存的网站密码'));
    }
    return SubPage(title: '已保存的网站密码', onRefresh: _load, children: [
      LGroup(children: [
        for (final c in _list)
          LRow(
            icon: LIcons.globe,
            title: c.origin,
            subtitle: c.lastUsedAt > 0 ? '${c.username} · 上次使用 ${fmtDateTime(c.lastUsedAt)}' : c.username,
            trailing: LIconButton(LIcons.delete, tooltip: '删除', onPressed: () => _delete(c)),
          ),
      ]),
    ]);
  }
}

class LocationGroup extends StatelessWidget {
  const LocationGroup({super.key});

  @override
  Widget build(BuildContext context) {
    final app = Scope.of<AppState>(context);
    return LGroup(title: '位置', children: [
      LSwitchRow(
        icon: LucideIcons.mapPin,
        title: '允许 AI 获取位置',
        info: '模型需要知道你在哪里时（例如问当地天气、附近的地方），会通过这台设备获取一次位置。每台设备单独设置。',
        value: app.locationEnabled,
        onChanged: app.setLocationEnabled,
      ),
    ]);
  }
}

// ---------------- 通知 ----------------

class NotifyGroup extends StatefulWidget {
  const NotifyGroup({super.key});

  @override
  State<NotifyGroup> createState() => _NotifyGroupState();
}

class _NotifyGroupState extends State<NotifyGroup> {
  @override
  Widget build(BuildContext context) {
    final prefs = Scope.of<AppState>(context).prefs;
    return LGroup(title: '通知', children: [
      LSwitchRow(
        icon: LIcons.bell,
        title: '系统通知',
        info: '任务完成、需要确认、会话出错时弹系统通知。手机上 App 在后台时收不到，请用邮件通知。',
        value: prefs.systemNotify,
        onChanged: (v) {
          setState(() => prefs.systemNotify = v);
          SettingsHooks.systemNotifyChanged?.call(v);
        },
      ),
      LRow(icon: LucideIcons.mail, title: '邮件通知', chevron: true, onTap: () => pushSub(context, (_) => const EmailPrefsView())),
    ]);
  }
}

class EmailPrefsView extends StatefulWidget {
  final EmailPrefs? initial;
  const EmailPrefsView({super.key, this.initial});

  @override
  State<EmailPrefsView> createState() => _EmailPrefsViewState();
}

class _EmailPrefsViewState extends State<EmailPrefsView> {
  late EmailPrefs? _p = widget.initial;

  AppState get app => Scope.read<AppState>(context);

  @override
  void initState() {
    super.initState();
    if (widget.initial == null) _load();
  }

  Future<void> _load() async {
    try {
      final r = jMap(await app.client?.get('/api/me/notify-prefs'));
      if (mounted) setState(() => _p = EmailPrefs.fromJson(jMap(r['email'])));
    } catch (e) {
      app.showToast(errText(e));
    }
  }

  Future<void> _set(EmailPrefs n) async {
    final old = _p;
    setState(() => _p = n);
    try {
      await app.client!.put('/api/me/notify-prefs', {'email': n.toJson()});
    } catch (e) {
      app.showToast(errText(e));
      if (mounted) setState(() => _p = old);
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = Scope.of<AppState>(context);
    final c = context.lc;
    final p = _p;
    final noEmail = (app.me?.user.email ?? '').isEmpty;
    return SubPage(title: '邮件通知', children: [
      if (noEmail)
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Padding(padding: const EdgeInsets.only(top: 2), child: Icon(LucideIcons.mail, size: 16, color: c.warning)),
          const SizedBox(width: 8),
          Expanded(child: Text('还没有邮箱，收不到邮件。请在「账号」里填写，或联系管理员。', style: TextStyle(fontSize: c.body, color: c.text2))),
        ]),
      if (p == null)
        const Padding(padding: EdgeInsets.all(20), child: Center(child: LSpinner()))
      else
        LGroup(title: '发邮件的情况', children: [
          LSwitchRow(title: '定时任务完成', value: p.taskDone, onChanged: (v) => _set(p.copyWith(taskDone: v))),
          LSwitchRow(title: '定时任务失败', value: p.taskFailed, onChanged: (v) => _set(p.copyWith(taskFailed: v))),
          LSwitchRow(title: '需要确认', value: p.confirm, onChanged: (v) => _set(p.copyWith(confirm: v))),
          LSwitchRow(title: '会话出错', value: p.sessionError, onChanged: (v) => _set(p.copyWith(sessionError: v))),
        ]),
    ]);
  }
}

// ---------------- 外观、关于、退出 ----------------

class AppearanceGroup extends StatelessWidget {
  const AppearanceGroup({super.key});

  @override
  Widget build(BuildContext context) {
    final app = Scope.of<AppState>(context);
    return LGroup(title: '外观', children: [
      LRow(
        icon: LIcons.system,
        title: '主题',
        trailing: LSegmented<ThemePref>(
          items: const [(ThemePref.system, '跟随系统', null), (ThemePref.light, '浅色', null), (ThemePref.dark, '深色', null)],
          value: app.theme,
          onChanged: (v) => app.theme = v,
        ),
      ),
      if (context.lc.desktop)
        LRow(
          icon: LucideIcons.keyboard,
          title: '发送消息',
          info: const InfoTip('Enter 发送时用 Shift + Enter 换行；⌘/Ctrl + Enter 发送时 Enter 换行。'),
          trailing: LSelect<SendKey>(
            title: '发送消息',
            width: 300,
            items: const [(SendKey.enter, 'Enter 发送，Shift + Enter 换行'), (SendKey.modEnter, '⌘/Ctrl + Enter 发送，Enter 换行')],
            value: app.sendKey,
            onChanged: (v) => app.sendKey = v,
          ),
        ),
    ]);
  }
}

class AboutGroup extends StatelessWidget {
  const AboutGroup({super.key});

  /// 桌面与安卓能检查更新（iOS 走 App Store）
  static bool get _canUpdate => isDesktopPlatform || (!kIsWeb && defaultTargetPlatform == TargetPlatform.android);

  @override
  Widget build(BuildContext context) {
    final app = Scope.of<AppState>(context);
    final c = context.lc;
    final server = app.client?.addr.display ?? app.creds?.server ?? '';
    final sv = app.serverInfo?.version ?? '';
    return LGroup(title: '关于', children: [
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Row(children: [
          const Mascot(size: 44),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Limon', style: TextStyle(fontSize: c.body, fontWeight: FontWeight.w600, color: c.text)),
              SelectableText('版本 ${app.appVersion}', style: TextStyle(fontSize: c.small, color: c.text2)),
            ]),
          ),
        ]),
      ),
      LRow(icon: LIcons.server, title: '服务器', subtitle: [server, if (sv.isNotEmpty) '版本 $sv'].where((e) => e.isNotEmpty).join(' · ')),
      if (_canUpdate) const _UpdateRow(),
      LRow(icon: LIcons.fileText, title: '开源许可', chevron: true, onTap: () => pushSub(context, (_) => const LicensesView())),
    ]);
  }
}

/// 「软件更新」：状态、进度与主按钮（检查更新 / 下载 / 立即更新 / 重试）
class _UpdateRow extends StatelessWidget {
  const _UpdateRow();

  @override
  Widget build(BuildContext context) {
    final s = SettingsHooks.updateStatus;
    if (s == null) {
      return LRow(
        icon: LIcons.refresh,
        title: '检查更新',
        chevron: true,
        onTap: () {
          final f = SettingsHooks.checkUpdate;
          if (f == null) {
            Scope.read<AppState>(context).showToast('这个版本还不能在应用里检查更新');
          } else {
            f(context);
          }
        },
      );
    }
    return ListenableBuilder(listenable: s, builder: (context, _) => _build(context, s));
  }

  Widget _build(BuildContext context, UpdateStatus s) {
    final c = context.lc;
    final mobile = !isDesktopPlatform;
    final pct = s.fraction == null ? '' : '（${(s.fraction! * 100).floor()}%）';
    final last = s.lastCheck == null ? '' : '上次检查 ${fmtMsgTime(s.lastCheck!.millisecondsSinceEpoch)}';
    final (String sub, Color? subColor) = switch (s.phase) {
      UpdatePhase.idle => (last.isEmpty ? '已是最新版本' : '已是最新版本 · $last', null),
      UpdatePhase.checking => ('正在检查…', null),
      UpdatePhase.available => ('有新版本 ${s.version}${s.size > 0 ? ' · ${fmtBytes(s.size)}' : ''}', null),
      UpdatePhase.downloading => ('正在下载 ${s.version}$pct', null),
      UpdatePhase.ready => (mobile ? '${s.version} 已下载好，点安装' : '${s.version} 已下载好，可以立即更新', null),
      UpdatePhase.installing => (s.step, null),
      UpdatePhase.failed => (s.error, c.danger),
    };
    Future<void> act() async => SettingsHooks.updateAction?.call(context);
    final Widget trailing = switch (s.phase) {
      UpdatePhase.idle => LButton('检查更新', onPressed: () => SettingsHooks.checkUpdate?.call(context)),
      UpdatePhase.checking || UpdatePhase.installing => LSpinner(size: 16, color: c.text2),
      UpdatePhase.available => LButton.primary(s.installable ? '下载并安装' : '查看', onPressed: act),
      UpdatePhase.downloading => LButton('查看', onPressed: act),
      UpdatePhase.ready => LButton.primary(mobile ? '安装' : '立即更新', onPressed: act),
      UpdatePhase.failed => LButton('重试', onPressed: act),
    };
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
        Row(children: [
          Icon(LIcons.refresh, size: c.desktop ? 16 : 19, color: c.text2),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
              Row(children: [
                Text('软件更新', style: TextStyle(fontSize: c.body, color: c.text)),
                if (s.hasUpdate) ...[const SizedBox(width: 6), Container(width: 7, height: 7, decoration: BoxDecoration(color: c.danger, shape: BoxShape.circle))],
              ]),
              const SizedBox(height: 1),
              AnimatedSwitcher(
                duration: const Duration(milliseconds: 180),
                child: Text(sub, key: ValueKey(sub), maxLines: 3, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: c.small, color: subColor ?? c.text2)),
              ),
            ]),
          ),
          const SizedBox(width: 8),
          trailing,
        ]),
        AnimatedSize(
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOutCubic,
          child: s.phase == UpdatePhase.downloading
              ? Padding(
                  padding: const EdgeInsets.only(top: 10, left: 31),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(2),
                    child: LinearProgressIndicator(value: s.fraction, minHeight: 4, color: c.primary, backgroundColor: c.divider),
                  ),
                )
              : const SizedBox(width: double.infinity),
        ),
      ]),
    );
  }
}

class LogoutGroup extends StatelessWidget {
  const LogoutGroup({super.key});

  @override
  Widget build(BuildContext context) {
    final app = Scope.of<AppState>(context);
    return LGroup(children: [
      LRow(
        icon: LIcons.logout,
        title: '退出登录',
        subtitle: app.me?.user.name,
        danger: true,
        onTap: () async {
          final ok = await confirmDialog(context, title: '退出登录', message: '退出后需要重新输入服务器地址、用户名和密码。', confirmLabel: '退出登录', danger: true);
          if (ok) app.logout();
        },
      ),
    ]);
  }
}

/// 开源许可：用到的开源软件（Flutter 收集的各依赖包许可），点开看全文
class LicensesView extends StatefulWidget {
  const LicensesView({super.key});

  @override
  State<LicensesView> createState() => _LicensesViewState();
}

class _LicensesViewState extends State<LicensesView> {
  final Map<String, List<String>> _byPackage = {};
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    await for (final e in LicenseRegistry.licenses) {
      final text = e.paragraphs.map((p) => p.text).join('\n\n');
      for (final p in e.packages) {
        _byPackage.putIfAbsent(p, () => []).add(text);
      }
    }
    if (mounted) setState(() => _loading = false);
  }

  @override
  Widget build(BuildContext context) {
    final names = _byPackage.keys.toList()..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    return SubPage(title: '开源许可', children: [
      LGroup(children: [
        const LRow(title: 'Limon', value: 'MIT'),
        const LRow(title: 'Lucide 图标', value: 'ISC'),
        if (_loading) const MutedRow('正在加载…'),
        for (final n in names)
          LRow(
            title: n,
            value: _byPackage[n]!.length > 1 ? '${_byPackage[n]!.length} 份' : null,
            chevron: true,
            onTap: () => pushSub(context, (_) => _LicenseText(name: n, texts: _byPackage[n]!)),
          ),
      ]),
    ]);
  }
}

class _LicenseText extends StatelessWidget {
  final String name;
  final List<String> texts;
  const _LicenseText({required this.name, required this.texts});

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    return SubPage(title: name, children: [
      for (final t in texts)
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(color: c.bg2, borderRadius: BorderRadius.circular(LimonRadius.card), border: Border.all(color: c.divider)),
          child: SelectableText(t, style: TextStyle(fontSize: c.small, height: 1.5, color: c.text, fontFamily: monoFont, fontFamilyFallback: c.monoFallback)),
        ),
    ]);
  }
}
