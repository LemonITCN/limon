/// 登录（docs/ui.md 3.1）、改密码、解锁（3.2）、启动中 / 连不上。
library;

import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';

import '../chat/message_widgets.dart' show Mascot;
import '../core/client.dart';
import '../state/app_state.dart';
import '../state/scope.dart';
import '../ui/widgets.dart';
import '../platform/window.dart';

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
    _server.dispose();
    _user.dispose();
    _pass.dispose();
    _code.dispose();
    super.dispose();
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
      if (mounted) setState(() => _error = _errText(e));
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

  @override
  Widget build(BuildContext context) {
    if (_ticket != null) return _totpStep(context);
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
      const SizedBox(height: 8),
      Center(child: LLink('退出登录', color: context.lc.text2, onTap: app.logout)),
    ]);
  }
}
