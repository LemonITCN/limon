/// 扫一扫（手机端，对话首页右上角「+」）：扫电脑端 / 网页登录页的二维码登录，或扫 worker 命令行里的二维码把那台电脑加进来。
///
/// 二维码内容（docs/api.md）：
/// - `limon://login?id=<id>&c=<code>`：电脑端登录（确认后电脑端登录这个账号；开了两步验证的，电脑端还要输验证码）
/// - `limon://worker?id=<id>&c=<code>`：worker 扫码加入（确认后那台电脑成为这个账号的 worker，不用两步验证）
///
/// 安卓、iOS 用 mobile_scanner 自己画取景界面；鸿蒙调系统扫码界面（ScanKit）。
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../core/client.dart';
import '../models/json.dart';
import '../platform/ohos.dart';
import '../state/app_state.dart';
import '../state/scope.dart';
import '../ui/widgets.dart';
import 'kit.dart';

/// 打开扫一扫：扫到 Limon 的二维码后进确认页
Future<void> openScanner(BuildContext context) async {
  final app = Scope.read<AppState>(context);
  String? code;
  if (LimonOhos.isOhos) {
    try {
      code = await LimonOhos.scanQr();
    } on OhosException catch (e) {
      app.showToast(e.message);
      return;
    }
  } else {
    code = await Navigator.of(context, rootNavigator: true).push<String>(MaterialPageRoute(fullscreenDialog: true, builder: (_) => const _ScannerPage()));
  }
  if (code == null || !context.mounted) return;
  await handleScanned(context, code);
}

/// 处理扫到的内容
Future<void> handleScanned(BuildContext context, String raw) async {
  final app = Scope.read<AppState>(context);
  final u = Uri.tryParse(raw.trim());
  final id = u?.queryParameters['id'] ?? '', c = u?.queryParameters['c'] ?? '';
  if (u == null || u.scheme != 'limon' || id.isEmpty || c.isEmpty || (u.host != 'login' && u.host != 'worker')) {
    app.showToast('不是 Limon 的二维码');
    return;
  }
  final worker = u.host == 'worker';
  final client = app.client;
  if (client == null) return;
  Map<String, dynamic> info;
  try {
    info = jMap(await client.post(worker ? '/api/worker/qr-join/scan' : '/api/auth/qr/scan', {'id': id, 'code': c}));
  } on LimonError catch (e) {
    app.showToast(e.message);
    return;
  }
  if (!context.mounted) return;
  await Navigator.of(context, rootNavigator: true).push<void>(MaterialPageRoute(
    fullscreenDialog: true,
    builder: (ctx) => Material(color: ctx.lc.bg, child: _ConfirmPage(worker: worker, id: id, code: c, info: info)),
  ));
}

// ---------------- 取景 ----------------

class _ScannerPage extends StatefulWidget {
  const _ScannerPage();

  @override
  State<_ScannerPage> createState() => _ScannerPageState();
}

class _ScannerPageState extends State<_ScannerPage> with SingleTickerProviderStateMixin {
  final _ctl = MobileScannerController(formats: const [BarcodeFormat.qrCode], detectionSpeed: DetectionSpeed.noDuplicates);
  late final _line = AnimationController(vsync: this, duration: const Duration(milliseconds: 1800))..repeat();
  bool _done = false;
  bool _torch = false;

  @override
  void dispose() {
    _line.dispose();
    unawaited(_ctl.dispose());
    super.dispose();
  }

  void _onDetect(BarcodeCapture cap) {
    if (_done) return;
    final v = cap.barcodes.map((b) => b.rawValue).whereType<String>().firstOrNull;
    if (v == null || v.isEmpty) return;
    _done = true;
    Navigator.pop(context, v);
  }

  @override
  Widget build(BuildContext context) {
    final pad = MediaQuery.paddingOf(context);
    return Material(
      color: Colors.black,
      child: LayoutBuilder(builder: (context, cons) {
        final side = (cons.maxWidth * 0.68).clamp(200.0, 320.0);
        final rect = Rect.fromCenter(center: Offset(cons.maxWidth / 2, cons.maxHeight * 0.45), width: side, height: side);
        return Stack(children: [
          Positioned.fill(
            child: MobileScanner(
              controller: _ctl,
              onDetect: _onDetect,
              errorBuilder: (context, error) => Center(
                child: Padding(
                  padding: const EdgeInsets.all(32),
                  child: Text(
                    error.errorCode == MobileScannerErrorCode.permissionDenied ? '没有相机权限，请在系统设置里允许 Limon 使用相机' : '打不开相机',
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: Colors.white, fontSize: 15),
                  ),
                ),
              ),
            ),
          ),
          Positioned.fill(child: CustomPaint(painter: _MaskPainter(rect))),
          // 扫描线
          AnimatedBuilder(
            animation: _line,
            builder: (context, _) => Positioned(
              left: rect.left + 12,
              width: rect.width - 24,
              top: rect.top + 8 + (rect.height - 16) * Curves.easeInOut.transform(_line.value),
              child: Container(
                height: 2,
                decoration: BoxDecoration(
                  gradient: const LinearGradient(colors: [Color(0x00FFE73C), Color(0xFFFFE73C), Color(0x00FFE73C)]),
                  boxShadow: [BoxShadow(color: const Color(0xFFFFE73C).withValues(alpha: 0.5), blurRadius: 8)],
                ),
              ),
            ),
          ),
          Positioned(
            left: 0,
            right: 0,
            top: rect.bottom + 24,
            child: const Text('扫描电脑上 Limon 登录页或 worker 显示的二维码', textAlign: TextAlign.center, style: TextStyle(color: Colors.white70, fontSize: 14)),
          ),
          Positioned(
            top: pad.top + 6,
            left: 8,
            child: _RoundButton(icon: LIcons.close, tooltip: '关闭', onTap: () => Navigator.pop(context)),
          ),
          Positioned(
            bottom: pad.bottom + 36,
            left: 0,
            right: 0,
            child: Center(
              child: _RoundButton(
                icon: _torch ? LIcons.zap : LIcons.zapOff,
                tooltip: _torch ? '关闭手电筒' : '打开手电筒',
                large: true,
                onTap: () async {
                  await _ctl.toggleTorch();
                  if (mounted) setState(() => _torch = !_torch);
                },
              ),
            ),
          ),
        ]);
      }),
    );
  }
}

class _MaskPainter extends CustomPainter {
  final Rect hole;
  _MaskPainter(this.hole);

  @override
  void paint(Canvas canvas, Size size) {
    final r = RRect.fromRectAndRadius(hole, const Radius.circular(18));
    final path = Path()
      ..addRect(Offset.zero & size)
      ..addRRect(r)
      ..fillType = PathFillType.evenOdd;
    canvas.drawPath(path, Paint()..color = Colors.black.withValues(alpha: 0.55));
    // 四角
    final p = Paint()
      ..color = const Color(0xFFFFE73C)
      ..strokeWidth = 4
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;
    const l = 26.0;
    final h = hole;
    for (final (o, dx, dy) in [(h.topLeft, 1.0, 1.0), (h.topRight, -1.0, 1.0), (h.bottomLeft, 1.0, -1.0), (h.bottomRight, -1.0, -1.0)]) {
      final path = Path()
        ..moveTo(o.dx, o.dy + dy * l)
        ..lineTo(o.dx, o.dy + dy * 10)
        ..quadraticBezierTo(o.dx, o.dy, o.dx + dx * 10, o.dy)
        ..lineTo(o.dx + dx * l, o.dy);
      canvas.drawPath(path, p);
    }
  }

  @override
  bool shouldRepaint(_MaskPainter old) => old.hole != hole;
}

class _RoundButton extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;
  final bool large;
  const _RoundButton({required this.icon, required this.tooltip, required this.onTap, this.large = false});

  @override
  Widget build(BuildContext context) {
    final s = large ? 56.0 : 40.0;
    return Pressable(
      onTap: onTap,
      tooltip: tooltip,
      builder: (context, hovered, pressed) => AnimatedScale(
        scale: pressed ? 0.92 : 1,
        duration: const Duration(milliseconds: 120),
        child: Container(
          width: s,
          height: s,
          decoration: BoxDecoration(color: Colors.white.withValues(alpha: pressed ? 0.28 : 0.18), shape: BoxShape.circle),
          child: Icon(icon, color: Colors.white, size: large ? 24 : 20),
        ),
      ),
    );
  }
}

// ---------------- 确认 ----------------

class _ConfirmPage extends StatefulWidget {
  final bool worker;
  final String id;
  final String code;
  final Map<String, dynamic> info;
  const _ConfirmPage({required this.worker, required this.id, required this.code, required this.info});

  @override
  State<_ConfirmPage> createState() => _ConfirmPageState();
}

class _ConfirmPageState extends State<_ConfirmPage> {
  late final _name = TextEditingController(text: jStr(widget.info['name']));
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  static String _platformName(String p) => switch (p) {
        'macos' => 'Mac',
        'windows' => 'Windows',
        'linux' => 'Linux',
        'web' => '浏览器',
        'harmony' => '鸿蒙',
        'android' => '安卓',
        'ios' => 'iOS',
        _ => p,
      };

  Future<void> _answer(bool approve) async {
    final app = Scope.read<AppState>(context);
    final c = app.client;
    if (c == null || _busy) return;
    if (approve && widget.worker && _name.text.trim().isEmpty) {
      setState(() => _error = '请填写名字');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await c.post(widget.worker ? '/api/worker/qr-join/approve' : '/api/auth/qr/approve', {
        'id': widget.id,
        'code': widget.code,
        'approve': approve,
        if (approve && widget.worker) 'name': _name.text.trim(),
      });
      if (!mounted) return;
      Navigator.pop(context);
      if (approve) app.showToast(widget.worker ? '已确认，那台电脑正在加入' : '已确认登录');
      if (approve && widget.worker) unawaited(Future.delayed(const Duration(seconds: 4), app.loadWorkers));
    } on LimonError catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    final i = widget.info;
    final platform = jStr(i['platform']);
    final web = platform == 'web';
    final host = jStr(widget.worker ? i['hostname'] : i['device_name']);
    final ip = jStr(i['ip']);
    final title = widget.worker ? '把这台电脑加入为 Worker' : (web ? '登录 Limon 网页版' : '登录 Limon ${_platformName(platform)} 客户端');
    return Column(children: [
      LTopBar(leading: [LIconButton(LIcons.close, tooltip: '关闭', onPressed: () => Navigator.maybePop(context))]),
      Expanded(
        child: ListView(padding: const EdgeInsets.fromLTRB(28, 24, 28, 24), children: [
          Center(
            child: Container(
              width: 88,
              height: 88,
              decoration: BoxDecoration(color: c.dark ? c.bg2 : c.bg2, borderRadius: BorderRadius.circular(24), border: Border.all(color: c.divider)),
              child: Icon(widget.worker ? LIcons.worker : (web ? LIcons.globe : LIcons.laptop), size: 40, color: c.text),
            ),
          ),
          const SizedBox(height: 22),
          Text(title, textAlign: TextAlign.center, style: TextStyle(fontSize: c.title + 1, fontWeight: FontWeight.w600, color: c.text)),
          const SizedBox(height: 18),
          LGroup(children: [
            if (host.isNotEmpty) LRow(title: widget.worker ? '主机名' : '设备', value: host),
            if (platform.isNotEmpty) LRow(title: '系统', value: _platformName(platform)),
            if (ip.isNotEmpty) LRow(title: 'IP', value: ip),
          ]),
          if (widget.worker) ...[
            const SizedBox(height: 18),
            Field('Worker 名字', child: LTextField(controller: _name, placeholder: '例如 家里的树莓派')),
          ],
          const SizedBox(height: 12),
          if (_error != null) ErrorBar(_error!),
        ]),
      ),
      SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(28, 8, 28, 20),
          child: Column(children: [
            LButton.primary(widget.worker ? '加入' : '登录', large: true, expand: true, loading: _busy, onPressed: _busy ? null : () => _answer(true)),
            const SizedBox(height: 10),
            LButton(widget.worker ? '取消' : '取消登录', large: true, expand: true, kind: LButtonKind.ghost, onPressed: _busy ? null : () => _answer(false)),
          ]),
        ),
      ),
    ]);
  }
}
