/// 检查更新（docs/spec.md 10，行为同旧客户端）：经服务器镜像查 control 的新版本（`GET /api/update/latest?component=control`），
/// 客户端不直接查官网或 GitHub——服务器每小时两边都查、验签后把安装包镜像下来，内网里的客户端也能升级。
///
/// - 进入主界面 10 秒后查一次，之后每 6 小时一次；手机回到前台时距上次超过 6 小时也查。自动检查没有新版本、或是用户跳过的版本时不打扰。
/// - 有新版本弹「有新版本」：跳过这个版本 / 稍后 / 下载并安装。下载后先验 control 发布签名（Ed25519）再核对 SHA-256，
///   然后按平台替换并重开（update_install.dart）；安卓交给系统安装器；iOS 只提示有新版本。
/// - 设置「关于 → 检查更新」走 [SettingsHooks.checkUpdate]：没有新版本时提示「已是最新版本」。
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../core/client.dart';
import '../pages/settings_page.dart' show SettingsHooks;
import '../state/app_state.dart';
import '../ui/widgets.dart';
import 'ohos.dart';
import 'update_core.dart';
import 'update_install.dart';

class Updater {
  static Updater? _instance;

  final AppState app;
  Timer? _timer;
  Timer? _first;
  AppLifecycleListener? _life;
  bool _busy = false;
  bool _wasMain = false;

  /// iOS：这次运行里已经提示过的版本
  String? _toldVersion;

  Updater._(this.app);

  static const _kLastCheck = 'update_last_check';
  static const _kSkipped = 'update_skipped';

  /// 应用启动时调用一次：接上设置里的「检查更新」，并开始自动检查
  static void attach(AppState app) {
    if (kIsWeb || _instance != null) return;
    final u = _instance = Updater._(app);
    SettingsHooks.checkUpdate = (context) => u.check(manual: true, context: context);
    app.addListener(u._onApp);
    u._timer = Timer.periodic(const Duration(minutes: 30), (_) => u._auto());
    if (isMobileOs) {
      u._life = AppLifecycleListener(onResume: u._auto);
    }
    unawaited(cleanupOldFiles());
    u._onApp();
  }

  /// 测试用
  @visibleForTesting
  static void detach() {
    final u = _instance;
    if (u == null) return;
    u.app.removeListener(u._onApp);
    u._timer?.cancel();
    u._first?.cancel();
    u._life?.dispose();
    _instance = null;
    SettingsHooks.checkUpdate = null;
  }

  void _onApp() {
    final main = app.phase == AppPhase.main && app.client != null;
    if (main && !_wasMain) {
      // 每次进入主界面（启动、重新登录）10 秒后查一次
      _first?.cancel();
      _first = Timer(const Duration(seconds: 10), () => _auto(force: true));
    }
    _wasMain = main;
  }

  int get _lastCheck => int.tryParse(app.storage.getString(_kLastCheck) ?? '') ?? 0;

  void _auto({bool force = false}) {
    if (app.phase != AppPhase.main || app.client == null) return;
    final due = DateTime.now().millisecondsSinceEpoch - _lastCheck >= updateCheckInterval.inMilliseconds;
    // 桌面每次启动都查（docs/spec.md 10）；手机只在超过 6 小时时查
    if (!due && !(force && !isMobileOs)) return;
    unawaited(check(manual: false));
  }

  /// 检查更新。[manual] 为用户点的「检查更新」：结果都提示；自动检查只在有新版本时弹出。
  Future<void> check({required bool manual, BuildContext? context}) async {
    final client = app.client;
    if (client == null) return;
    if (_busy) {
      if (manual) app.showToast('正在检查更新…');
      return;
    }
    _busy = true;
    UpdateLatest latest;
    try {
      latest = UpdateLatest.fromJson(Map<String, dynamic>.from(await client.get(latestQuery()) as Map));
      await app.storage.setString(_kLastCheck, '${DateTime.now().millisecondsSinceEpoch}');
    } on LimonError catch (e) {
      if (manual) app.showToast(e.message);
      return;
    } catch (e) {
      if (manual) app.showToast('检查更新失败：$e');
      return;
    } finally {
      _busy = false;
    }
    final v = latest.version;
    if (v.isEmpty || !versionNewer(v, app.appVersion)) {
      if (manual) app.showToast('已是最新版本（${app.appVersion}）');
      return;
    }
    final kind = currentPackageKind();
    if (kind == null) {
      // iOS、鸿蒙：没有应用内升级，只提示
      if (manual || _toldVersion != v) app.showToast('Limon 有新版本 $v');
      _toldVersion = v;
      return;
    }
    final file = pickAsset(latest.files, v, kind, arch: Platform.isLinux ? linuxArch() : 'x86_64');
    if (file == null) {
      if (manual) app.showToast('服务器上没有这个平台的 Limon $v 安装包');
      return;
    }
    if (!manual && app.storage.getString(_kSkipped) == v) return;
    var ctx = _rootContext();
    if (context != null && context.mounted) ctx = context;
    if (ctx == null || !ctx.mounted) return;
    final choice = await showDialog<UpdateChoice>(
      context: ctx,
      useRootNavigator: true,
      builder: (_) => UpdateDialog(version: v, current: app.appVersion, notes: latest.notes),
    );
    switch (choice) {
      case UpdateChoice.skip:
        await app.storage.setString(_kSkipped, v);
      case UpdateChoice.install:
        final c2 = (ctx.mounted ? ctx : _rootContext());
        if (c2 != null && c2.mounted) await _install(c2, latest, file, kind);
      case UpdateChoice.later || null:
        break;
    }
  }

  Future<void> _install(BuildContext context, UpdateLatest latest, UpdateFile file, PackageKind kind) async {
    final client = app.client;
    if (client == null || _busy) return;
    _busy = true;
    final nav = Navigator.of(context, rootNavigator: true);
    var progressOpen = true;
    unawaited(showDialog<void>(
      context: context,
      useRootNavigator: true,
      barrierDismissible: false,
      builder: (_) => PopScope(canPop: false, child: _ProgressDialog(text: '正在下载 Limon ${latest.version}…')),
    ).then((_) => progressOpen = false));
    void closeProgress() {
      if (progressOpen && nav.mounted) nav.pop();
      progressOpen = false;
    }

    String? error;
    InstallResult? result;
    try {
      final sums = await client.download(latest.sumsUrl);
      final sig = String.fromCharCodes(await client.download(latest.sigUrl));
      // 先验签名清单，再下安装包
      if (!await verifySums(sums, sig)) {
        error = '发布签名不对，已拒绝这个更新';
      } else {
        final data = await client.download(file.url);
        error = await verifyPackage(sums: sums, signature: sig, fileName: file.name, version: latest.version, file: data);
        if (error == null) result = await installPackage(kind, file.name, data);
      }
    } on LimonError catch (e) {
      error = e.message;
    } on InstallError catch (e) {
      error = e.message;
    } catch (e) {
      error = '更新失败：$e';
    } finally {
      _busy = false;
      closeProgress();
    }
    if (error != null) {
      if (context.mounted) await _info(context, '无法更新', error);
      return;
    }
    switch (result) {
      case InstallRestart():
        exit(0);
      case InstallManual(:final message):
        if (context.mounted) await _info(context, '请手动更新', message);
      case InstallHandedOff(:final message):
        if (message != null) app.showToast(message);
      case InstallCancelled():
        app.showToast('已取消安装');
      case null:
        break;
    }
  }

  Future<void> _info(BuildContext context, String title, String message) => showDialog<void>(
        context: context,
        useRootNavigator: true,
        builder: (ctx) => LDialog(title: title, content: Text(message), actions: [LButton.primary('好', onPressed: () => Navigator.pop(ctx))]),
      );

  /// 自动检查时没有页面传进来的 context：用应用根 Navigator 的
  static BuildContext? _rootContext() {
    NavigatorState? found;
    void visit(Element e) {
      if (found != null) return;
      if (e is StatefulElement && e.state is NavigatorState) {
        found = e.state as NavigatorState;
        return;
      }
      e.visitChildElements(visit);
    }

    final root = WidgetsBinding.instance.rootElement;
    if (root == null) return null;
    visit(root);
    return found?.overlay?.context ?? found?.context;
  }
}

enum UpdateChoice { skip, later, install }

/// 「有新版本」对话框
class UpdateDialog extends StatelessWidget {
  final String version;
  final String current;
  final String notes;
  const UpdateDialog({super.key, required this.version, required this.current, this.notes = ''});

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    return LDialog(
      title: '有新版本',
      width: 460,
      content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('Limon $version 可以更新了（当前 $current）。', style: TextStyle(color: c.text, fontSize: c.body)),
        if (notes.isNotEmpty) ...[
          const SizedBox(height: 10),
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 240),
            child: SingleChildScrollView(child: SelectableText(notes, style: TextStyle(color: c.text2, fontSize: c.small, height: 1.5))),
          ),
        ],
      ]),
      actions: [
        LButton('跳过这个版本', kind: LButtonKind.ghost, onPressed: () => Navigator.pop(context, UpdateChoice.skip)),
        LButton('稍后', onPressed: () => Navigator.pop(context, UpdateChoice.later)),
        LButton.primary('下载并安装', onPressed: () => Navigator.pop(context, UpdateChoice.install)),
      ],
    );
  }
}

class _ProgressDialog extends StatelessWidget {
  final String text;
  const _ProgressDialog({required this.text});

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    return LDialog(
      title: '更新',
      content: Row(children: [
        LSpinner(size: 16, color: c.text2),
        const SizedBox(width: 10),
        Expanded(child: Text(text)),
      ]),
    );
  }
}
