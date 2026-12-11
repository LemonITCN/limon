/// 登录（docs/ui.md 3.1）、改密码、解锁（3.2）、启动中 / 连不上。
library;

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';

import '../chat/message_widgets.dart' show Mascot;
import '../core/client.dart';
import '../core/diagnose.dart';
import '../core/server_addr.dart';
import '../state/app_state.dart';
import '../state/scope.dart';
import '../ui/widgets.dart';
import '../platform/ohos.dart' show isMobileOs;
import '../platform/window.dart';
import 'settings_page.dart' show QrView;

String _errText(Object e) => e is LimonError ? e.message : (e is FormatException ? e.message : e.toString());

/// 居中的窄卡片布局（登录、解锁等）
class _AuthFrame extends StatelessWidget {
  final List<Widget> children;
  const _AuthFrame({required this.children});

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    return Material(
      color: c.bg,
      child: Stack(children: [
        // macOS 透明标题栏：顶部留出拖动区
        if (LimonWindow.unifiedTitleBar) const Positioned(left: 0, right: 0, top: 0, height: 40, child: WindowDragArea(child: SizedBox.expand())),
        SafeArea(
          child: LayoutBuilder(
            builder: (context, cons) => SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
              child: ConstrainedBox(
                constraints: BoxConstraints(minHeight: cons.maxHeight - 48),
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 360),
                    child: AutofillGroup(child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: children)),
                  ),
                ),
              ),
            ),
          ),
        ),
      ]),
    );
  }
}

class _Brand extends StatelessWidget {
  final String title;
  final String? subtitle;
  const _Brand({required this.title, this.subtitle});

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    return Column(children: [
      const Mascot(size: 72),
      const SizedBox(height: 12),
      Text(title, textAlign: TextAlign.center, style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700, color: c.text)),
      if (subtitle != null) ...[const SizedBox(height: 4), Text(subtitle!, textAlign: TextAlign.center, style: TextStyle(fontSize: c.body, color: c.text2))],
      const SizedBox(height: 28),
    ]);
  }
}

class _ErrorText extends StatelessWidget {
  final String? text;
  const _ErrorText(this.text);

  @override
  Widget build(BuildContext context) {
    if (text == null || text!.isEmpty) return const SizedBox.shrink();
    final c = context.lc;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Padding(padding: const EdgeInsets.only(top: 2), child: Icon(LIcons.alert, size: 15, color: c.danger)),
        const SizedBox(width: 6),
        Expanded(child: Text(text!, style: TextStyle(fontSize: c.body - 1, color: c.danger))),
      ]),
    );
  }
}

/// 连不上时的「连接诊断」：一步步试域名解析、TCP 连接、证书，说清卡在哪一步
class DiagnoseLink extends StatelessWidget {
  final String server;
  const DiagnoseLink(this.server, {super.key});

  @override
  Widget build(BuildContext context) => Center(
        child: LLink('连接诊断', onTap: () {
          ServerAddr addr;
          try {
            addr = ServerAddr.parse(server);
          } on FormatException catch (e) {
            Scope.read<AppState>(context).showToast(e.message);
            return;
          }
          showDialog<void>(context: context, useRootNavigator: true, builder: (_) => _DiagnoseDialog(addr));
        }),
      );
}

class _DiagnoseDialog extends StatefulWidget {
  final ServerAddr addr;
  const _DiagnoseDialog(this.addr);

  @override
  State<_DiagnoseDialog> createState() => _DiagnoseDialogState();
}

class _DiagnoseDialogState extends State<_DiagnoseDialog> {
  Diagnosis? _d;

  @override
  void initState() {
    super.initState();
    diagnoseConnection(widget.addr).then((d) {
      if (mounted) setState(() => _d = d);
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    final d = _d;
    return LDialog(
      title: '连接诊断',
      width: 480,
      content: AnimatedSize(
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOutCubic,
        child: d == null
            ? Row(children: [LSpinner(size: 16, color: c.text2), const SizedBox(width: 10), Text('正在检查 ${widget.addr.display}…', style: TextStyle(color: c.text, fontSize: c.body - 1))])
            : Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                Text(d.summary, style: TextStyle(color: d.ok ? c.success : c.danger, fontSize: c.body, fontWeight: FontWeight.w600)),
                const SizedBox(height: 10),
                for (final s in d.steps)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Padding(padding: const EdgeInsets.only(top: 2), child: Icon(s.ok ? LIcons.check : LIcons.close, size: 15, color: s.ok ? c.success : c.danger)),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text(s.title, style: TextStyle(color: c.text, fontSize: c.body - 1, fontWeight: FontWeight.w500)),
                          SelectableText(s.detail, style: TextStyle(color: c.text2, fontSize: c.small + 0.5)),
                        ]),
                      ),
                    ]),
                  ),
              ]),
      ),
      actions: [
        if (d != null)
          LButton('复制结果', icon: LIcons.copy, onPressed: () {
            Clipboard.setData(ClipboardData(text: '服务器 ${widget.addr.display}\n${d.text}'));
            Scope.read<AppState>(context).showToast('已复制');
          }),
        LButton.primary('关闭', onPressed: () => Navigator.pop(context)),
      ],
    );
  }
}

/// 登录：服务器地址（历史下拉）、用户名、密码；需要验证码时第二步
class LoginPage extends StatefulWidget {
  const LoginPage({super.key});

  @override
  State<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends State<LoginPage> {
  final _server = TextEditingController();
  final _user = TextEditingController();
  final _pass = TextEditingController();
  final _code = TextEditingController();
  bool _busy = false;
  String? _error;

  /// 上次出错是连不上（显示「连接诊断」）
  bool _netError = false;

  /// 扫码登录（只在电脑上：手机是扫码的那一端）
  bool _qrMode = false;
  Map<String, dynamic>? _qr;
  String _qrStatus = '';
  String _qrUser = '';
  bool _qrLoading = false;
  Timer? _qrTimer;

  /// 第二步：验证码票据
  String? _ticket;
  bool _recovery = false;

  @override
  void initState() {
    super.initState();
    final app = Scope.read<AppState>(context);
    final servers = app.prefs.servers;
    if (servers.isNotEmpty) _server.text = servers.first;
    _user.text = app.prefs.lastUsername;
  }

  @override
  void dispose() {
    _qrTimer?.cancel();
    _server.dispose();
    _user.dispose();
    _pass.dispose();
    _code.dispose();
    super.dispose();
  }

  Future<void> _qrStart() async {
    if (_server.text.trim().isEmpty) {
      setState(() => _error = '请先填写服务器地址');
      return;
    }
    _qrTimer?.cancel();
    setState(() {
      _qrLoading = true;
      _error = null;
      _netError = false;
    });
    try {
      final r = await Scope.read<AppState>(context).qrLoginCreate(_server.text.trim());
      if (!mounted) return;
      setState(() {
        _qr = r;
        _qrStatus = 'pending';
        _qrUser = '';
      });
      _qrTimer = Timer.periodic(const Duration(milliseconds: 1500), (_) => _qrPoll());
    } catch (e) {
      if (mounted) {
        setState(() {
          _qr = null;
          _error = _errText(e);
          _netError = e is LimonError && e.code == 'network';
        });
      }
    } finally {
      if (mounted) setState(() => _qrLoading = false);
    }
  }

  bool _polling = false;

  Future<void> _qrPoll() async {
    final q = _qr;
    if (q == null || _polling || !mounted) return;
    _polling = true;
    try {
      final (status, step, j) = await Scope.read<AppState>(context).qrLoginPoll('${q['id']}', '${q['poll_key']}');
      if (!mounted) return;
      if (status != 'pending' && status != 'scanned') _qrTimer?.cancel();
      final user = j['user'] is Map ? '${(j['user'] as Map)['display_name'] ?? (j['user'] as Map)['username'] ?? ''}' : '';
      setState(() {
        _qrStatus = status;
        if (user.isNotEmpty) _qrUser = user;
        if (step is LoginNeedTotp) {
          _ticket = step.ticket;
          _code.clear();
        }
      });
    } catch (e) {
      // 偶尔一次没查到不打扰，过期由服务器的 expired 告诉
    } finally {
      _polling = false;
    }
  }

  void _setQrMode(bool on) {
    _qrTimer?.cancel();
    setState(() {
      _qrMode = on;
      _qr = null;
      _error = null;
      _netError = false;
    });
    if (on && _server.text.trim().isNotEmpty) _qrStart();
  }

  Future<void> _login() async {
    if (_busy) return;
    if (_server.text.trim().isEmpty || _user.text.trim().isEmpty || _pass.text.isEmpty) {
      setState(() => _error = '请填写服务器地址、用户名和密码');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final r = await Scope.read<AppState>(context).login(_server.text.trim(), _user.text.trim(), _pass.text);
      if (!mounted) return;
      if (r is LoginNeedTotp) {
        setState(() {
          _ticket = r.ticket;
          _code.clear();
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = _errText(e);
          _netError = e is LimonError && e.code == 'network';
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _submitCode(String code) async {
    if (_busy || _ticket == null) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await Scope.read<AppState>(context).loginTotp(_ticket!, code, _user.text.trim(), _pass.text);
    } catch (e) {
      if (mounted) {
        setState(() => _error = _errText(e));
        _code.clear();
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _serverField(BuildContext context, {ValueChanged<String>? onSubmitted}) {
    final app = Scope.read<AppState>(context);
    final servers = app.prefs.servers;
    return LTextField(
      controller: _server,
      label: '服务器地址',
      placeholder: 'host:port#sha256-…',
      keyboardType: TextInputType.url,
      textInputAction: TextInputAction.next,
      onSubmitted: onSubmitted,
      suffix: servers.isEmpty
          ? null
          : Builder(
              builder: (bctx) => LIconButton(LIcons.history, tooltip: '最近的服务器', size: 16, onPressed: () async {
                final v = await showMenuBelow<String>(bctx, [for (final s in servers) LMenuItem(s, _short(s), icon: LIcons.server)]);
                if (v != null) {
                  _server.text = v;
                  if (_qrMode) _qrStart();
                }
              }),
            ),
    );
  }

  Widget _qrStep(BuildContext context) {
    final c = context.lc;
    final q = _qr;
    final content = q == null ? '' : 'limon://login?id=${Uri.encodeQueryComponent('${q['id']}')}&c=${Uri.encodeQueryComponent('${q['code']}')}';
    final (String? overlay, IconData? icon) = switch (_qrStatus) {
      'scanned' => (_qrUser.isEmpty ? '已扫码，请在手机上确认' : '$_qrUser 已扫码\n请在手机上确认', LIcons.check),
      'denied' => ('已在手机上取消', LIcons.close),
      'expired' => ('二维码已过期', LIcons.refresh),
      _ => (null, null),
    };
    final canRefresh = _qrStatus == 'expired' || _qrStatus == 'denied';
    return _AuthFrame(children: [
      const _Brand(title: '扫码登录', subtitle: '用手机 Limon 首页右上角 + → 扫一扫'),
      _serverField(context, onSubmitted: (_) => _qrStart()),
      const SizedBox(height: 18),
      Center(
        child: SizedBox(
          width: 212,
          height: 212,
          child: Stack(children: [
            Positioned.fill(
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 200),
                child: q == null
                    ? Container(
                        key: const ValueKey('empty'),
                        decoration: BoxDecoration(color: c.bg2, borderRadius: BorderRadius.circular(14), border: Border.all(color: c.divider)),
                        alignment: Alignment.center,
                        child: _qrLoading
                            ? LSpinner(size: 20, color: c.text2)
                            : LButton(_server.text.trim().isEmpty ? '先填服务器地址' : '获取二维码', onPressed: _server.text.trim().isEmpty ? null : _qrStart),
                      )
                    : Container(
                        key: ValueKey(content),
                        padding: const EdgeInsets.all(6),
                        decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(14), border: Border.all(color: c.divider)),
                        child: QrView(content, size: 200),
                      ),
              ),
            ),
            if (overlay != null)
              Positioned.fill(
                child: Pressable(
                  onTap: canRefresh ? _qrStart : null,
                  builder: (context, hovered, pressed) => AnimatedContainer(
                    duration: const Duration(milliseconds: 160),
                    decoration: BoxDecoration(
                      color: (c.dark ? c.bg2 : c.bg).withValues(alpha: hovered ? 0.97 : 0.93),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    alignment: Alignment.center,
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      Container(
                        width: 40,
                        height: 40,
                        decoration: BoxDecoration(color: _qrStatus == 'scanned' ? c.success : c.text2, shape: BoxShape.circle),
                        child: Icon(icon, color: Colors.white, size: 22),
                      ),
                      const SizedBox(height: 10),
                      Text(overlay, textAlign: TextAlign.center, style: TextStyle(color: c.text, fontSize: c.body - 1, fontWeight: FontWeight.w500)),
                      if (canRefresh) ...[const SizedBox(height: 4), Text('点击刷新', style: TextStyle(color: c.text2, fontSize: c.small))],
                    ]),
                  ),
                ),
              ),
          ]),
        ),
      ),
      const SizedBox(height: 16),
      _ErrorText(_error),
      if (_netError && _error != null) ...[DiagnoseLink(_server.text.trim()), const SizedBox(height: 8)],
      Center(child: LLink('用账号密码登录', onTap: () => _setQrMode(false))),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    if (_ticket != null) return _totpStep(context);
    if (_qrMode) return _qrStep(context);
    final app = Scope.read<AppState>(context);
    final servers = app.prefs.servers;
    return _AuthFrame(children: [
      const _Brand(title: '登录 Limon'),
      LTextField(
        controller: _server,
        label: '服务器地址',
        placeholder: 'host:port#sha256-…',
        keyboardType: TextInputType.url,
        textInputAction: TextInputAction.next,
        suffix: servers.isEmpty
            ? null
            : Builder(
                builder: (bctx) => LIconButton(LIcons.history, tooltip: '最近的服务器', size: 16, onPressed: () async {
                  final v = await showMenuBelow<String>(bctx, [for (final s in servers) LMenuItem(s, _short(s), icon: LIcons.server)]);
                  if (v != null) _server.text = v;
                }),
              ),
      ),
      const SizedBox(height: 14),
      LTextField(controller: _user, label: '用户名', autofillHints: const [AutofillHints.username], textInputAction: TextInputAction.next),
      const SizedBox(height: 14),
      LTextField(controller: _pass, label: '密码', obscure: true, autofillHints: const [AutofillHints.password], textInputAction: TextInputAction.done, onSubmitted: (_) => _login()),
      const SizedBox(height: 20),
      _ErrorText(_error),
      LButton.primary('登录', large: true, expand: true, loading: _busy, onPressed: _login),
      if (_netError && _error != null) ...[const SizedBox(height: 12), DiagnoseLink(_server.text.trim())],
      // 电脑端可以用手机扫码登录（手机是扫码的那一端）
      if (!isMobileOs) ...[const SizedBox(height: 14), Center(child: LLink('用手机扫码登录', onTap: () => _setQrMode(true)))],
    ]);
  }

  /// 历史地址显示时去掉过长的指纹
  static String _short(String s) {
    final i = s.indexOf('#sha256-');
    if (i < 0) return s;
    final fp = s.substring(i + 8);
    return '${s.substring(0, i)} · ${fp.length > 8 ? fp.substring(0, 8) : fp}…';
  }

  Widget _totpStep(BuildContext context) {
    return _AuthFrame(children: [
      _Brand(title: '两步验证', subtitle: _recovery ? '输入一个恢复码' : '输入验证器里的 6 位验证码'),
      CodeInput(key: ValueKey(_recovery), controller: _code, recovery: _recovery, enabled: !_busy, onCompleted: _submitCode),
      const SizedBox(height: 16),
      _ErrorText(_error),
      if (_recovery) LButton.primary('验证', large: true, expand: true, loading: _busy, onPressed: () => _submitCode(_code.text.trim())),
      if (!_recovery && _busy) const Center(child: LSpinner(size: 20)),
      const SizedBox(height: 8),
      Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
        LLink('返回', color: context.lc.text2, onTap: () => setState(() {
              _ticket = null;
              _recovery = false;
              _error = null;
              if (_qrMode) {
                _qr = null;
                _qrStatus = '';
              }
            })),
        LLink(_recovery ? '使用验证码' : '使用恢复码', onTap: () => setState(() {
              _recovery = !_recovery;
              _code.clear();
              _error = null;
            })),
      ]),
    ]);
  }
}

/// 被要求改密码（管理员重置后首次登录）
class ChangePasswordPage extends StatefulWidget {
  const ChangePasswordPage({super.key});

  @override
  State<ChangePasswordPage> createState() => _ChangePasswordPageState();
}

class _ChangePasswordPageState extends State<ChangePasswordPage> {
  final _old = TextEditingController();
  final _new = TextEditingController();
  final _again = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _old.text = Scope.read<AppState>(context).pendingPassword ?? '';
  }

  @override
  void dispose() {
    _old.dispose();
    _new.dispose();
    _again.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy) return;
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
    try {
      await Scope.read<AppState>(context).changePassword(_old.text, _new.text);
    } catch (e) {
      if (mounted) setState(() => _error = _errText(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = Scope.read<AppState>(context);
    final hasOld = (app.pendingPassword ?? '').isNotEmpty;
    return _AuthFrame(children: [
      const _Brand(title: '修改密码', subtitle: '管理员要求你先设置新密码'),
      if (!hasOld) ...[LTextField(controller: _old, label: '当前密码', obscure: true), const SizedBox(height: 14)],
      LTextField(controller: _new, label: '新密码', placeholder: '至少 10 位', obscure: true, autofillHints: const [AutofillHints.newPassword]),
      const SizedBox(height: 14),
      LTextField(controller: _again, label: '再输一次', obscure: true, onSubmitted: (_) => _submit()),
      const SizedBox(height: 20),
      _ErrorText(_error),
      LButton.primary('确定', large: true, expand: true, loading: _busy, onPressed: _submit),
      const SizedBox(height: 8),
      Center(child: LLink('退出登录', color: context.lc.text2, onTap: app.logout)),
    ]);
  }
}

/// 解锁页的生物识别（第 4 阶段由 lib/platform/device.dart 接上；没接上时只有验证码）
abstract final class UnlockHooks {
  /// 现在能不能用生物识别解锁（方式选了生物识别、本机有密钥、设备可用）
  static bool Function()? canBiometric;

  /// Face ID / 触控 ID / 指纹 / Windows Hello
  static String biometricName = '生物识别';

  /// 面容类用 scan-face 图标，否则 fingerprint
  static bool biometricFace = false;

  /// 弹系统生物识别框并解锁：成功返回 true（之后由 AppState 进主界面），取消或失败返回 false；
  /// 失败时 [onError] 收到给用户看的话（取消时不调）
  static Future<bool> Function(void Function(String message) onError)? unlockBiometric;
}

/// 解锁遮罩（两步验证模式为「每次进入 App」，docs/ui.md 3.2）：生物识别按钮（打开即自动弹一次）或验证码输入框
class UnlockPage extends StatefulWidget {
  const UnlockPage({super.key});

  @override
  State<UnlockPage> createState() => _UnlockPageState();
}

class _UnlockPageState extends State<UnlockPage> {
  final _code = TextEditingController();
  bool _busy = false;
  bool _useCode = false;
  String? _error;

  bool get _canBio => UnlockHooks.canBiometric?.call() == true && UnlockHooks.unlockBiometric != null;

  @override
  void initState() {
    super.initState();
    if (_canBio) WidgetsBinding.instance.addPostFrameCallback((_) => _bio());
  }

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  Future<void> _submit(String code) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await Scope.read<AppState>(context).unlock(code);
    } catch (e) {
      if (mounted) {
        setState(() => _error = _errText(e));
        _code.clear();
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _bio() async {
    final f = UnlockHooks.unlockBiometric;
    if (_busy || f == null || !mounted) return;
    setState(() {
      _busy = true;
      _error = null;
      _useCode = false;
    });
    String? err;
    final ok = await f((m) => err = m);
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (!ok) {
        _error = err;
        _useCode = true;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final app = Scope.of<AppState>(context);
    final name = app.me?.user.name ?? app.creds?.username ?? '';
    final bio = _canBio;
    final bioName = UnlockHooks.biometricName;
    return _AuthFrame(children: [
      _Brand(title: 'Limon 已锁定', subtitle: name.isEmpty ? null : name),
      if (bio && !_useCode) ...[
        LButton.primary('使用 $bioName 解锁',
            large: true, expand: true, loading: _busy, icon: UnlockHooks.biometricFace ? LucideIcons.scanFace : LucideIcons.fingerprint, onPressed: _bio),
        const SizedBox(height: 12),
        Center(child: LLink('改用验证码', onTap: () => setState(() => _useCode = true))),
        const SizedBox(height: 8),
        _ErrorText(_error),
      ] else ...[
        CodeInput(controller: _code, enabled: !_busy, onCompleted: _submit),
        const SizedBox(height: 16),
        _ErrorText(_error),
        if (_busy) const Center(child: LSpinner(size: 20)),
        if (bio) ...[const SizedBox(height: 4), Center(child: LLink('使用 $bioName', onTap: _bio))],
      ],
      const SizedBox(height: 8),
      Center(child: LLink('退出登录', color: context.lc.text2, onTap: app.logout)),
    ]);
  }
}

/// 启动中
class LaunchPage extends StatelessWidget {
  const LaunchPage({super.key});

  @override
  Widget build(BuildContext context) => Material(color: context.lc.bg, child: const Center(child: Mascot(size: 72)));
}

/// 冷启动连不上服务器
class OfflinePage extends StatelessWidget {
  const OfflinePage({super.key});

  @override
  Widget build(BuildContext context) {
    final app = Scope.of<AppState>(context);
    return _AuthFrame(children: [
      _Brand(title: '连不上服务器', subtitle: app.offlineMessage),
      LButton.primary('重试', large: true, expand: true, icon: LIcons.retry, onPressed: app.retryLaunch),
      const SizedBox(height: 12),
      if (app.creds != null) ...[DiagnoseLink(app.creds!.server), const SizedBox(height: 8)],
      Center(child: LLink('退出登录', color: context.lc.text2, onTap: app.logout)),
    ]);
  }
}
