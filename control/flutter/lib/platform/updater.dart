/// 检查更新（docs/spec.md 10）：服务器镜像（`GET /api/update/latest?component=control`）、官网、GitHub 三处同时查，取最新的版本；
/// 同一版本按服务器 → 官网 → GitHub 的顺序下载，前一处失败换下一处。服务器每小时同步一次镜像，内网里的客户端只靠它也能升级；
/// 服务器还没同步到新版时直接从官网升。不管从哪下都要验 control 发布签名。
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

import '../chat/message_text.dart' show MessageText;
import '../core/client.dart';
import '../pages/settings_page.dart' show SettingsHooks;
import '../state/app_state.dart';
import '../ui/widgets.dart';
import 'ohos.dart';
import 'update_core.dart';
import 'update_install.dart';
import 'update_public.dart';
import 'update_status.dart';

export 'update_status.dart';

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
    SettingsHooks.updateAction = u.act;
    SettingsHooks.updateStatus = status;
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
    SettingsHooks.updateAction = null;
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

  /// 当前状态（设置「关于 → 软件更新」、对话框、小红点都看它）
  static final UpdateStatus status = UpdateStatus();

  UpdateLatest? _latest;

  /// 查到的同一新版本在服务器镜像 / 官网与 GitHub 上的信息（没有这一版的为 null），下载时按这个顺序试
  UpdateLatest? _fromServer;
  UpdateLatest? _fromPublic;
  UpdateFile? _file;
  PackageKind? _kind;
  Uint8List? _ready;
  bool _cancel = false;

  /// 对话框开着（下载完直接装）；点了「后台下载」后为 false，下载完提示一次
  bool _dialogOpen = false;

  /// 检查更新。[manual] 为用户点的「检查更新」：结果都提示；自动检查只在有新版本时弹出。
  Future<void> check({required bool manual, BuildContext? context}) async {
    final client = app.client;
    if (client == null) return;
    // 已经在下载、已下载好：直接打开对话框看进度 / 安装
    if (status.phase == UpdatePhase.downloading || status.phase == UpdatePhase.ready || status.phase == UpdatePhase.installing) {
      if (manual) await _showDialog(context);
      return;
    }
    if (_busy) {
      if (manual) app.showToast('正在检查更新…');
      return;
    }
    _busy = true;
    final prev = status.phase;
    status.set(phase: UpdatePhase.checking);
    UpdateLatest? fromServer, fromPublic;
    Object? serverErr, publicErr;
    try {
      await Future.wait([
        () async {
          try {
            fromServer = UpdateLatest.fromJson(Map<String, dynamic>.from(await client.get(latestQuery()) as Map));
          } catch (e) {
            serverErr = e;
          }
        }(),
        () async {
          try {
            fromPublic = await fetchPublicLatest(app.appVersion);
          } catch (e) {
            publicErr = e;
          }
        }(),
      ]);
    } finally {
      _busy = false;
    }
    if (serverErr != null && publicErr != null) {
      status.set(phase: prev == UpdatePhase.checking ? UpdatePhase.idle : prev);
      final se = serverErr is LimonError ? (serverErr as LimonError).message : '$serverErr';
      if (manual) app.showToast('检查更新失败：服务器（$se），官网与 GitHub（$publicErr）');
      return;
    }
    await app.storage.setString(_kLastCheck, '${DateTime.now().millisecondsSinceEpoch}');
    status.set(lastCheck: DateTime.now());
    final latest = pickNewest(fromServer, fromPublic) ?? const UpdateLatest();
    _fromServer = fromServer?.version == latest.version ? fromServer : null;
    _fromPublic = fromPublic?.version == latest.version ? fromPublic : null;
    final v = latest.version;
    if (v.isEmpty || !versionNewer(v, app.appVersion)) {
      status.set(phase: UpdatePhase.idle, version: '', notes: '', size: 0);
      if (manual) app.showToast('已是最新版本（${app.appVersion}）');
      return;
    }
    final kind = currentPackageKind();
    final file = kind == null ? null : pickAsset(latest.files, v, kind, arch: Platform.isLinux ? linuxArch() : 'x86_64');
    _latest = latest;
    _kind = kind;
    _file = file;
    status.set(phase: UpdatePhase.available, version: v, notes: latest.notes, size: file?.size ?? 0, error: '', done: 0, total: 0, installable: file != null);
    if (kind == null) {
      // iOS、鸿蒙：没有应用内升级，只提示
      if (manual || _toldVersion != v) app.showToast('Limon 有新版本 $v');
      _toldVersion = v;
      return;
    }
    if (file == null) {
      if (manual) app.showToast('没有这个平台的 Limon $v 安装包');
      return;
    }
    if (!manual && app.storage.getString(_kSkipped) == v) return;
    await _showDialog(context != null && context.mounted ? context : null);
  }

  /// 打开「发现新版本」对话框（按当前状态显示：说明 / 下载进度 / 安装中 / 失败）
  Future<void> _showDialog(BuildContext? context) async {
    var ctx = _rootContext();
    if (context != null && context.mounted) ctx = context;
    if (ctx == null || !ctx.mounted || _dialogOpen) return;
    _dialogOpen = true;
    final choice = await showDialog<UpdateChoice>(
      context: ctx,
      useRootNavigator: true,
      barrierDismissible: false,
      builder: (_) => UpdateDialog(version: status.version, current: app.appVersion, notes: status.notes, status: status, onAction: _onDialogAction),
    );
    _dialogOpen = false;
    if (choice == UpdateChoice.skip) await app.storage.setString(_kSkipped, status.version);
  }

  /// 对话框里的按钮（下载、立即更新、重试）；关对话框由对话框自己做
  void _onDialogAction(UpdateChoice c) {
    switch (c) {
      case UpdateChoice.install:
        if (status.phase == UpdatePhase.ready) {
          unawaited(_installReady());
        } else {
          unawaited(download());
        }
      case UpdateChoice.background:
        _dialogOpen = false;
      case UpdateChoice.skip || UpdateChoice.later:
        break;
    }
  }

  /// 设置里的「立即更新」「下载」按钮
  Future<void> act(BuildContext context) async {
    switch (status.phase) {
      case UpdatePhase.ready:
        await _installReady();
      case UpdatePhase.available || UpdatePhase.failed:
        unawaited(download());
        await _showDialog(context);
      case UpdatePhase.downloading || UpdatePhase.installing:
        await _showDialog(context);
      case UpdatePhase.idle || UpdatePhase.checking:
        await check(manual: true, context: context);
    }
  }

  /// 下载、验签、核对；手机直接交给系统安装器，桌面开着对话框时直接安装，否则等「立即更新」
  Future<void> download() async {
    final client = app.client, latest = _latest, file = _file, kind = _kind;
    if (client == null || latest == null || file == null || kind == null) return;
    if (status.phase == UpdatePhase.downloading || status.phase == UpdatePhase.installing) return;
    _cancel = false;
    status.set(phase: UpdatePhase.downloading, done: 0, total: file.size, error: '');
    String? error;
    Uint8List? data;
    final errors = <String>[];
    // 服务器有这一版先从服务器下，失败再走官网（官网文件不行自动换 GitHub）
    for (final src in [_fromServer, _fromPublic].nonNulls) {
      final f = src.files.where((x) => x.name == file.name).firstOrNull;
      if (f == null) continue;
      final server = src.source == 'server';
      Future<Uint8List> get(String url, String fallback, {bool progress = false}) => server
          ? (progress ? client.downloadWithProgress(url, (d, t) => status.set(done: d, total: t), sizeHint: f.size, cancelled: () => _cancel) : client.download(url))
          : downloadPublic(url, fallback, app.appVersion, onProgress: progress ? (d, t) => status.set(done: d, total: t) : null, sizeHint: f.size, cancelled: () => _cancel);
      String? e;
      Uint8List? d;
      try {
        final sums = await get(src.sumsUrl, src.sumsFallback);
        final sig = String.fromCharCodes(await get(src.sigUrl, src.sigFallback));
        // 先验签名清单，再下安装包
        if (!await verifySums(sums, sig)) {
          e = '发布签名不对，已拒绝这个更新';
        } else {
          status.set(done: 0, total: f.size);
          d = await get(f.url, f.fallback, progress: true);
          e = await verifyPackage(sums: sums, signature: sig, fileName: f.name, version: latest.version, file: d);
        }
      } on LimonError catch (x) {
        e = x.message;
      } catch (x) {
        e = '下载失败：$x';
      }
      if (_cancel) {
        error = '已取消下载';
        break;
      }
      if (e == null && d != null) {
        data = d;
        error = null;
        break;
      }
      errors.add('${server ? '服务器' : '官网'}：$e');
      error = errors.join('；');
    }
    if (data == null && errors.isEmpty && error == null) error = '没有可下载的安装包';
    if (error != null || data == null) {
      status.set(phase: UpdatePhase.failed, error: error ?? '下载失败');
      if (!_dialogOpen) app.showToast('Limon ${latest.version} 没有下载成功：${error ?? ''}');
      return;
    }
    _ready = data;
    status.set(phase: UpdatePhase.ready);
    if (kind == PackageKind.androidApk || _dialogOpen) {
      await _installReady();
    } else {
      // 后台下载完：提示一次
      await _showDialog(null);
    }
  }

  Future<void> _installReady() async {
    final data = _ready, file = _file, kind = _kind;
    if (data == null || file == null || kind == null || status.phase == UpdatePhase.installing) return;
    status.set(phase: UpdatePhase.installing, step: kind == PackageKind.androidApk ? '正在打开系统安装器…' : '正在替换应用，完成后会自动重新打开…');
    InstallResult? result;
    String? error;
    try {
      result = await installPackage(kind, file.name, data);
    } on InstallError catch (e) {
      error = e.message;
    } catch (e) {
      error = '更新失败：$e';
    }
    if (error != null) {
      status.set(phase: UpdatePhase.failed, error: error);
      return;
    }
    switch (result) {
      case InstallRestart():
        exit(0);
      case InstallManual(:final message):
        status.set(phase: UpdatePhase.ready);
        final ctx = _rootContext();
        if (ctx != null && ctx.mounted) await _info(ctx, '请手动更新', message);
      case InstallHandedOff(:final message):
        // 安卓交给系统安装器：安装包留着，装失败了还能再点「安装」
        status.set(phase: UpdatePhase.ready);
        if (message != null) app.showToast(message);
      case InstallCancelled():
        status.set(phase: UpdatePhase.ready);
        app.showToast('已取消安装');
      case null:
        status.set(phase: UpdatePhase.ready);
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

enum UpdateChoice { skip, later, install, background }

/// 「发现新版本」对话框：说明 → 下载进度 → 安装中；失败可重试。[status] 为空时只显示说明（golden 测试）。
class UpdateDialog extends StatelessWidget {
  final String version;
  final String current;
  final String notes;
  final UpdateStatus? status;
  final void Function(UpdateChoice)? onAction;
  const UpdateDialog({super.key, required this.version, required this.current, this.notes = '', this.status, this.onAction});

  @override
  Widget build(BuildContext context) {
    final s = status;
    if (s == null) return _build(context, UpdatePhase.available, null);
    return ListenableBuilder(listenable: s, builder: (context, _) => _build(context, s.phase, s));
  }

  Widget _build(BuildContext context, UpdatePhase phase, UpdateStatus? s) {
    final c = context.lc;
    final size = s?.size ?? 0;
    void pick(UpdateChoice ch, {bool close = false}) {
      onAction?.call(ch);
      if (close) Navigator.pop(context, ch);
    }

    final busy = phase == UpdatePhase.downloading || phase == UpdatePhase.installing;
    final actions = <Widget>[
      switch (phase) {
        UpdatePhase.downloading => LButton('后台下载', onPressed: () => pick(UpdateChoice.background, close: true)),
        UpdatePhase.installing => const SizedBox.shrink(),
        UpdatePhase.failed => LButton('关闭', onPressed: () => pick(UpdateChoice.later, close: true)),
        UpdatePhase.ready => LButton('稍后', onPressed: () => pick(UpdateChoice.later, close: true)),
        _ => LButton('跳过这个版本', kind: LButtonKind.ghost, onPressed: () => pick(UpdateChoice.skip, close: true)),
      },
      if (phase == UpdatePhase.available || phase == UpdatePhase.idle || phase == UpdatePhase.checking) LButton('稍后', onPressed: () => pick(UpdateChoice.later, close: true)),
      switch (phase) {
        UpdatePhase.downloading || UpdatePhase.installing => const SizedBox.shrink(),
        UpdatePhase.failed => LButton.primary('重试', onPressed: () => pick(UpdateChoice.install)),
        UpdatePhase.ready => LButton.primary(isMobileOs ? '安装' : '立即更新', onPressed: () => pick(UpdateChoice.install)),
        _ => LButton.primary('下载并安装', onPressed: () => pick(UpdateChoice.install)),
      },
    ];
    return PopScope(
      canPop: !busy,
      child: LDialog(
        width: 460,
        title: '发现新版本',
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            const Mascot(size: 44),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('Limon $version', style: TextStyle(color: c.text, fontSize: c.body + 1, fontWeight: FontWeight.w600)),
                const SizedBox(height: 2),
                Text('当前 $current${size > 0 ? ' · ${fmtBytes(size)}' : ''}', style: TextStyle(color: c.text2, fontSize: c.small)),
              ]),
            ),
          ]),
          const SizedBox(height: 14),
          AnimatedSize(
            duration: const Duration(milliseconds: 200),
            curve: Curves.easeOutCubic,
            alignment: Alignment.topCenter,
            child: switch (phase) {
              UpdatePhase.downloading => _Progress(s!),
              UpdatePhase.installing => Row(children: [
                  LSpinner(size: 16, color: c.text2),
                  const SizedBox(width: 10),
                  Expanded(child: Text(s!.step, style: TextStyle(color: c.text, fontSize: c.body - 1))),
                ]),
              UpdatePhase.failed => Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Icon(LIcons.alert, size: 16, color: c.danger),
                  const SizedBox(width: 8),
                  Expanded(child: Text(s!.error, style: TextStyle(color: c.danger, fontSize: c.body - 1))),
                ]),
              UpdatePhase.ready when !isMobileOs => Row(children: [
                  Icon(LIcons.check, size: 16, color: c.success),
                  const SizedBox(width: 8),
                  Expanded(child: Text('已下载好，立即更新会关闭并重新打开 Limon', style: TextStyle(color: c.text, fontSize: c.body - 1))),
                ]),
              _ => _Notes(notes),
            },
          ),
        ]),
        actions: actions,
      ),
    );
  }
}

class _Notes extends StatelessWidget {
  final String notes;
  const _Notes(this.notes);

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    return Container(
      width: double.infinity,
      constraints: const BoxConstraints(maxHeight: 240),
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      decoration: BoxDecoration(color: c.dark ? c.bg : c.bg2, borderRadius: BorderRadius.circular(10), border: Border.all(color: c.divider)),
      child: notes.isEmpty
          ? Text('这个版本没有填写更新说明', style: TextStyle(color: c.text2, fontSize: c.small + 0.5))
          : SingleChildScrollView(child: MessageText(notes, style: TextStyle(color: c.text, fontSize: c.body - 1, height: 1.5))),
    );
  }
}

class _Progress extends StatelessWidget {
  final UpdateStatus s;
  const _Progress(this.s);

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    final f = s.fraction;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      ClipRRect(
        borderRadius: BorderRadius.circular(3),
        child: TweenAnimationBuilder<double>(
          tween: Tween(end: f ?? 0),
          duration: const Duration(milliseconds: 200),
          builder: (context, v, _) => LinearProgressIndicator(value: f == null ? null : v, minHeight: 6, color: c.primary, backgroundColor: c.divider),
        ),
      ),
      const SizedBox(height: 8),
      Row(children: [
        Text(s.total > 0 ? '已下载 ${fmtBytes(s.done)} / ${fmtBytes(s.total)}' : '已下载 ${fmtBytes(s.done)}', style: TextStyle(color: c.text2, fontSize: c.small + 0.5)),
        const Spacer(),
        if (f != null) Text('${(f * 100).floor()}%', style: TextStyle(color: c.text2, fontSize: c.small + 0.5, fontFeatures: const [FontFeature.tabularFigures()])),
      ]),
      const SizedBox(height: 6),
      Text(isMobileOs ? '可以切走，下载在后台继续，下载完会打开系统安装器' : '可以点「后台下载」继续使用，下载完会提示更新', style: TextStyle(color: c.text2, fontSize: c.small)),
    ]);
  }
}
