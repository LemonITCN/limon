/// 全屏查看器（像微信）：盖住整个窗口 / 屏幕（手机隐藏状态栏），从缩略图放大进入、缩回退出；
/// 双指捏合 / 双击 / 滚轮缩放（最多 8 倍）、放大后拖动；左右滑、方向键或两侧箭头切换同一条消息里的图片、SVG、流程图、视频；
/// 手机下滑或点一下关闭，电脑点图片外面或按 Esc 关闭；顶部「名字  2 / 4」，底部「保存」「分享」（手机）/「保存」（电脑）。
library;

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:limon_diagram/limon_diagram.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:video_player/video_player.dart';

import '../chat/diagram_block.dart';
import '../core/client.dart';
import '../state/app_state.dart';
import '../state/scope.dart';
import '../ui/theme.dart';
import 'render.dart';
import 'save.dart';
import 'video.dart';
import 'viewer_item.dart';

export 'viewer_item.dart';

/// 打开查看器，从第 [index] 项开始看
Future<void> openViewer(BuildContext context, List<ViewerItem> items, int index) {
  if (items.isEmpty) return Future.value();
  return Navigator.of(context, rootNavigator: true).push(_ViewerRoute(items, index.clamp(0, items.length - 1)));
}

class _ViewerRoute extends PageRoute<void> {
  final List<ViewerItem> items;
  final int index;
  _ViewerRoute(this.items, this.index);

  @override
  bool get opaque => false;

  @override
  Color? get barrierColor => null;

  @override
  String? get barrierLabel => null;

  @override
  bool get maintainState => true;

  @override
  Duration get transitionDuration => const Duration(milliseconds: 260);

  @override
  Duration get reverseTransitionDuration => const Duration(milliseconds: 220);

  @override
  Widget buildPage(BuildContext context, Animation<double> animation, Animation<double> secondaryAnimation) =>
      ViewerPage(items: items, initial: index, animation: animation);

  @override
  Widget buildTransitions(BuildContext context, Animation<double> animation, Animation<double> secondaryAnimation, Widget child) => child;
}

/// 每一页的缩放状态
class _Zoom {
  double s = 1;
  Offset o = Offset.zero;
}

const _maxScale = 8.0;

class ViewerPage extends StatefulWidget {
  final List<ViewerItem> items;
  final int initial;

  /// 进入 / 退出的过程（0 → 1）
  final Animation<double> animation;

  const ViewerPage({super.key, required this.items, required this.initial, required this.animation});

  @override
  State<ViewerPage> createState() => _ViewerPageState();
}

class _ViewerPageState extends State<ViewerPage> with TickerProviderStateMixin {
  late int _index = widget.initial;
  late final List<_Zoom> _z = [for (var i = 0; i < widget.items.length; i++) _Zoom()];

  /// 已拿到的图片（附件先缩略图、后原图）与原始尺寸
  final Map<int, ImageProvider> _img = {};
  final Set<int> _full = {};
  final Map<int, Size> _nat = {};
  final Map<int, String> _err = {};
  final Set<int> _started = {};

  /// 视频：播放器与本地文件
  final Map<int, VideoPlayerController> _vc = {};
  final Map<int, File> _vf = {};

  /// 左右滑动中的偏移、下滑关闭中的偏移
  double _swipe = 0;
  Offset _drag = Offset.zero;

  late final AnimationController _anim = AnimationController(vsync: this, duration: const Duration(milliseconds: 220));
  VoidCallback? _animTick;

  Size _vp = Size.zero;
  bool _closing = false;
  Rect? _closeFrom;
  bool _busy = false;
  final _focus = FocusNode();

  // 手势
  String _mode = '';
  Offset _f0 = Offset.zero;
  double _s0 = 1;
  Offset _o0 = Offset.zero;
  Offset _tapPos = Offset.zero;
  Offset _dblPos = Offset.zero;

  List<ViewerItem> get items => widget.items;
  bool get _compact => _vp.width < 600;

  @override
  void initState() {
    super.initState();
    if (isPhonePlatform) SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    widget.animation.addStatusListener(_onRouteStatus);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    for (final k in [_index, _index - 1, _index + 1]) {
      if (k >= 0 && k < items.length) _load(k);
    }
  }

  void _onRouteStatus(AnimationStatus s) {
    // 系统返回键 / 手势返回：从当前位置缩回
    if (s == AnimationStatus.reverse && !_closing) {
      _closing = true;
      _closeFrom = _shownRect(_index);
    }
  }

  @override
  void dispose() {
    widget.animation.removeStatusListener(_onRouteStatus);
    if (isPhonePlatform) SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    _anim.dispose();
    _focus.dispose();
    super.dispose();
  }

  // ---------------- 数据 ----------------

  void _load(int i) {
    if (!_started.add(i)) return;
    final it = items[i];
    final app = Scope.read<AppState>(context);
    switch (it.kind) {
      case ViewerKind.attachment:
        final id = it.att!.id;
        app.attachmentBytes(id, thumb: true).then((b) {
          if (mounted && !_full.contains(i) && b.isNotEmpty) _setImage(i, MemoryImage(b), full: false);
        }, onError: (_) {});
        app.attachmentBytes(id, thumb: false).then((b) {
          if (mounted && b.isNotEmpty) _setImage(i, MemoryImage(b), full: true);
        }, onError: (Object e) {
          if (mounted && !_img.containsKey(i)) setState(() => _err[i] = e is LimonError ? e.message : '图片加载失败');
        });
      case ViewerKind.bytes:
        _setImage(i, MemoryImage(it.bytes!), full: true);
      case ViewerKind.network:
        _setImage(i, NetworkImage(it.url!), full: true);
      case ViewerKind.svg:
        svgSize(it.code!).then((s) {
          if (!mounted) return;
          setState(() => s == null ? _err[i] = 'SVG 无法显示' : _nat[i] = s);
        });
      case ViewerKind.diagram:
        final (d, err) = parseDiagram(it.code!);
        if (d == null) {
          _err[i] = err ?? '流程图无法显示';
        } else {
          try {
            _nat[i] = d.layout(diagramThemeOf(context)).size;
          } catch (e) {
            _err[i] = '$e';
          }
        }
      case ViewerKind.video:
        break;
    }
  }

  void _setImage(int i, ImageProvider p, {required bool full}) {
    final stream = p.resolve(ImageConfiguration.empty);
    late final ImageStreamListener l;
    l = ImageStreamListener((info, _) {
      stream.removeListener(l);
      if (!mounted) return;
      setState(() {
        if (full || !_full.contains(i)) {
          _img[i] = p;
          _nat[i] = Size(info.image.width.toDouble(), info.image.height.toDouble());
          if (full) _full.add(i);
          _err.remove(i);
        }
      });
    }, onError: (e, _) {
      stream.removeListener(l);
      if (mounted && !_img.containsKey(i)) setState(() => _err[i] = '图片加载失败');
    });
    stream.addListener(l);
  }

  // ---------------- 几何 ----------------

  bool _vector(int i) => items[i].kind == ViewerKind.svg || items[i].kind == ViewerKind.diagram;

  /// 第 i 页内容（未缩放时）在视口里的位置
  Rect _fit(int i) {
    final vp = _vp;
    final c = vp.center(Offset.zero);
    if (items[i].kind == ViewerKind.video) return Offset.zero & vp;
    var n = _nat[i];
    if (n == null || n.isEmpty) {
      // 还不知道尺寸：先按缩略图的比例
      final src = i == widget.initial ? items[i].source?.call() : null;
      n = src != null && !src.isEmpty ? src.size : Size(vp.shortestSide * 0.6, vp.shortestSide * 0.6);
    }
    double k;
    if (_vector(i)) {
      // 矢量图放大到撑满（最多 3 倍，太小的图不放得过分）
      k = math.min(3, math.min(vp.width * 0.92 / n.width, vp.height * 0.86 / n.height));
    } else if (_full.contains(i)) {
      // 位图按原尺寸，超出才缩小
      k = math.min(1, math.min(vp.width / n.width, vp.height / n.height));
    } else {
      k = math.min(vp.width / n.width, vp.height / n.height);
    }
    return Rect.fromCenter(center: c, width: n.width * k, height: n.height * k);
  }

  /// 当前显示的位置（含缩放、下滑）
  Rect _shownRect(int i) {
    final r = _fit(i);
    final z = _z[i];
    var s = z.s;
    var o = z.o;
    if (i == _index) {
      s *= _dragScale;
      o += _drag;
    }
    return Rect.fromCenter(center: r.center + o, width: r.width * s, height: r.height * s);
  }

  double get _dragK => (_drag.dy / 400).clamp(0.0, 1.0);
  double get _dragScale => 1 - _dragK * 0.3;

  void _clamp(int i) {
    final z = _z[i];
    final r = _fit(i);
    final mx = math.max(0.0, (r.width * z.s - _vp.width) / 2);
    final my = math.max(0.0, (r.height * z.s - _vp.height) / 2);
    z.o = Offset(z.o.dx.clamp(-mx, mx), z.o.dy.clamp(-my, my));
  }

  /// 以视口里的点 [f] 为中心缩放到 [ns]
  void _zoomAt(int i, double ns, Offset f) {
    final z = _z[i];
    ns = ns.clamp(1.0, _maxScale);
    final rc = _fit(i).center;
    final p = f - rc;
    z.o = p - (p - z.o) * (ns / z.s);
    z.s = ns;
    if (ns == 1) z.o = Offset.zero;
    _clamp(i);
  }

  // ---------------- 动画 ----------------

  void _animate(void Function(double t) apply, {Duration duration = const Duration(milliseconds: 220), VoidCallback? done}) {
    _anim.stop();
    if (_animTick != null) _anim.removeListener(_animTick!);
    final curve = CurvedAnimation(parent: _anim, curve: Curves.easeOutCubic);
    _animTick = () => setState(() => apply(curve.value));
    _anim
      ..duration = duration
      ..addListener(_animTick!);
    _anim.forward(from: 0).whenComplete(() => done?.call());
  }

  void _animateZoom(int i, double ns, Offset f) {
    final z = _z[i];
    final s0 = z.s, o0 = z.o;
    _zoomAt(i, ns, f);
    final s1 = z.s, o1 = z.o;
    z.s = s0;
    z.o = o0;
    _animate((t) {
      z.s = s0 + (s1 - s0) * t;
      z.o = Offset.lerp(o0, o1, t)!;
    });
  }

  void _resetZoom(int i, {bool animate = true}) {
    final z = _z[i];
    if (!animate) {
      z.s = 1;
      z.o = Offset.zero;
      return;
    }
    final s0 = z.s, o0 = z.o;
    _animate((t) {
      z.s = s0 + (1 - s0) * t;
      z.o = Offset.lerp(o0, Offset.zero, t)!;
    });
  }

  /// 换页（带滑动动画）
  void _go(int i) {
    i = i.clamp(0, items.length - 1);
    if (i != _index) {
      _vc[_index]?.pause();
      final old = _index;
      _resetZoom(old, animate: false);
      // 轨道位置换算到新页
      _swipe += (i - old) * _vp.width;
      _index = i;
      for (final k in [i, i - 1, i + 1]) {
        if (k >= 0 && k < items.length) _load(k);
      }
    }
    final from = _swipe;
    _animate((t) => _swipe = from * (1 - t), duration: const Duration(milliseconds: 250));
  }

  void _close() {
    if (_closing) return;
    _closing = true;
    _closeFrom = _shownRect(_index);
    _vc[_index]?.pause();
    Navigator.of(context).maybePop();
  }

  // ---------------- 手势 ----------------

  void _onScaleStart(ScaleStartDetails d) {
    if (_closing) return;
    _anim.stop();
    final z = _z[_index];
    _f0 = d.localFocalPoint;
    _s0 = z.s;
    _o0 = z.o;
    _mode = d.pointerCount >= 2 ? 'pinch' : '';
  }

  void _onScaleUpdate(ScaleUpdateDetails d) {
    if (_closing) return;
    final i = _index;
    final z = _z[i];
    if (items[i].zoomable && (d.pointerCount >= 2 || (d.scale - 1).abs() > 0.01 || _mode == 'pinch')) {
      if (_mode != 'pinch') {
        // 从平移转成捏合：以现在为起点
        _mode = 'pinch';
        _f0 = d.localFocalPoint;
        _s0 = z.s / (d.scale == 0 ? 1 : d.scale);
        _o0 = z.o;
      }
      setState(() {
        z.s = _s0;
        z.o = _o0;
        _zoomAt(i, _s0 * d.scale, _f0);
        z.o += d.localFocalPoint - _f0;
        _clamp(i);
      });
      return;
    }
    final delta = d.localFocalPoint - _f0;
    if (_mode.isEmpty) {
      if (delta.distance < 8) return;
      if (z.s > 1.01) {
        _mode = 'pan';
      } else if (delta.dx.abs() > delta.dy.abs()) {
        _mode = 'swipe';
      } else if (delta.dy > 0 && _compact) {
        _mode = 'down';
      } else {
        _mode = 'pan';
      }
    }
    setState(() {
      switch (_mode) {
        case 'pan':
          z.o = _o0 + delta;
          _clamp(i);
        case 'swipe':
          // 两头拖不动时加阻尼
          final edge = (i == 0 && delta.dx > 0) || (i == items.length - 1 && delta.dx < 0);
          _swipe = edge ? delta.dx / 3 : delta.dx;
        case 'down':
          _drag = delta;
      }
    });
  }

  void _onScaleEnd(ScaleEndDetails d) {
    if (_closing) return;
    final i = _index;
    final v = d.velocity.pixelsPerSecond;
    final mode = _mode;
    _mode = '';
    switch (mode) {
      case 'pinch':
        if (_z[i].s < 1.02) _resetZoom(i);
      case 'swipe':
        final dx = _swipe;
        final w = _vp.width;
        final fast = v.dx.abs() > 500;
        if ((dx < -w * 0.2 || (fast && v.dx < 0 && dx < -30)) && i < items.length - 1) {
          _go(i + 1);
        } else if ((dx > w * 0.2 || (fast && v.dx > 0 && dx > 30)) && i > 0) {
          _go(i - 1);
        } else {
          _go(i);
        }
      case 'down':
        if (_drag.dy > 120 || v.dy > 600) {
          _close();
        } else {
          final from = _drag;
          _animate((t) => _drag = Offset.lerp(from, Offset.zero, t)!);
        }
    }
  }

  void _onTap() {
    if (_closing) return;
    final it = items[_index];
    if (it.kind == ViewerKind.video) {
      final vc = _vc[_index];
      if (vc != null) {
        vc.value.isPlaying ? vc.pause() : vc.play();
        return;
      }
      if (_compact) _close();
      return;
    }
    // 手机上点一下关闭；电脑上点图片外面关闭
    if (_compact || !_shownRect(_index).contains(_tapPos)) _close();
  }

  void _onDoubleTap() {
    final i = _index;
    if (!items[i].zoomable || _closing) return;
    if (_z[i].s > 1.01) {
      _resetZoom(i);
    } else {
      _animateZoom(i, 2.5, _dblPos);
    }
  }

  void _onSignal(PointerSignalEvent e) {
    if (e is! PointerScrollEvent || _closing) return;
    final i = _index;
    if (!items[i].zoomable) return;
    GestureBinding.instance.pointerSignalResolver.register(e, (ev) {
      final s = ev as PointerScrollEvent;
      setState(() => _zoomAt(i, _z[i].s * math.exp(-s.scrollDelta.dy * 0.002), s.localPosition));
    });
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent e) {
    if (e is! KeyDownEvent && e is! KeyRepeatEvent) return KeyEventResult.ignored;
    final k = e.logicalKey;
    final i = _index;
    final center = _vp.center(Offset.zero);
    if (k == LogicalKeyboardKey.escape) {
      _close();
    } else if (k == LogicalKeyboardKey.arrowLeft) {
      if (i > 0) _go(i - 1);
    } else if (k == LogicalKeyboardKey.arrowRight) {
      if (i < items.length - 1) _go(i + 1);
    } else if ((k == LogicalKeyboardKey.equal || k == LogicalKeyboardKey.add || k == LogicalKeyboardKey.numpadAdd) && items[i].zoomable) {
      _animateZoom(i, _z[i].s * 1.5, center);
    } else if ((k == LogicalKeyboardKey.minus || k == LogicalKeyboardKey.numpadSubtract) && items[i].zoomable) {
      _animateZoom(i, _z[i].s / 1.5, center);
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  // ---------------- 保存 / 分享 ----------------

  /// 当前项要保存的内容：(文件名, mime, 字节, 文件路径)
  Future<(String, String, Uint8List?, String?)?> _payload() async {
    final it = items[_index];
    final app = Scope.read<AppState>(context);
    final c = context.lc;
    switch (it.kind) {
      case ViewerKind.attachment:
        final b = await app.attachmentBytes(it.att!.id, thumb: false);
        return (it.att!.name.isEmpty ? stampName(_ext(it.att!.mime)) : it.att!.name, it.att!.mime, b, null);
      case ViewerKind.bytes:
        return (stampName(_ext(it.mime)), it.mime, it.bytes, null);
      case ViewerKind.network:
        final b = await _fetch(it.url!);
        final seg = Uri.tryParse(it.url!)?.pathSegments.lastOrNull ?? '';
        return (seg.contains('.') ? seg : stampName('png'), _mimeOf(seg), b, null);
      case ViewerKind.svg:
        return (stampName('png'), 'image/png', await svgToPng(it.code!, c.bg), null);
      case ViewerKind.diagram:
        if (!mounted) return null;
        return (stampName('png'), 'image/png', await diagramToPng(it.code!, diagramThemeOf(context)), null);
      case ViewerKind.video:
        final f = _vf[_index] ?? await videoFile(app, it.att!);
        return (it.att!.name.isEmpty ? stampName('mp4') : it.att!.name, it.att!.mime, null, f.path);
    }
  }

  Future<void> _do({required bool share}) async {
    if (_busy) return;
    final app = Scope.read<AppState>(context);
    setState(() => _busy = true);
    try {
      final p = await _payload();
      if (p == null || !mounted) return;
      if (share) {
        await shareMedia(context, name: p.$1, mime: p.$2, bytes: p.$3, path: p.$4);
      } else {
        await saveMedia(context, name: p.$1, mime: p.$2, bytes: p.$3, path: p.$4);
      }
    } on LimonError catch (e) {
      app.showToast(e.message);
    } catch (e) {
      app.showToast(_vector(_index) ? '这张图没法转成 PNG' : '保存失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  static Future<Uint8List> _fetch(String url) async {
    final h = HttpClient()..connectionTimeout = const Duration(seconds: 15);
    try {
      final req = await h.getUrl(Uri.parse(url));
      final resp = await req.close();
      if (resp.statusCode != 200) throw HttpException('HTTP ${resp.statusCode}');
      final b = BytesBuilder(copy: false);
      await for (final chunk in resp) {
        b.add(chunk);
      }
      return b.takeBytes();
    } finally {
      h.close();
    }
  }

  static String _ext(String mime) => switch (mime) {
        'image/jpeg' => 'jpg',
        'image/gif' => 'gif',
        'image/webp' => 'webp',
        'image/svg+xml' => 'svg',
        _ when mime.startsWith('video/') => mime.substring(6),
        _ => 'png',
      };

  static String _mimeOf(String name) {
    final n = name.toLowerCase();
    if (n.endsWith('.jpg') || n.endsWith('.jpeg')) return 'image/jpeg';
    if (n.endsWith('.gif')) return 'image/gif';
    if (n.endsWith('.webp')) return 'image/webp';
    return 'image/png';
  }

  // ---------------- 绘制 ----------------

  @override
  Widget build(BuildContext context) {
    return Material(type: MaterialType.transparency, child: _body());
  }

  Widget _body() {
    return Focus(
      focusNode: _focus,
      autofocus: true,
      onKeyEvent: _onKey,
      child: LayoutBuilder(builder: (context, cons) {
        final vp = cons.biggest;
        if (vp != _vp) {
          final first = _vp == Size.zero;
          _vp = vp;
          if (!first) {
            for (var i = 0; i < _z.length; i++) {
              _clamp(i);
            }
          }
        }
        return AnimatedBuilder(
          animation: widget.animation,
          builder: (context, _) => _frame(context),
        );
      }),
    );
  }

  Widget _frame(BuildContext context) {
    final t = Curves.easeOutCubic.transform(widget.animation.value.clamp(0.0, 1.0));
    final entering = !_closing && widget.animation.status == AnimationStatus.forward;
    final transitioning = _closing || entering;
    final bg = (transitioning ? t : 1.0) * (1 - _dragK);
    final barsOn = !transitioning && _mode != 'down' && _drag == Offset.zero;
    final many = items.length > 1;
    final slides = <Widget>[];
    for (final i in [_index - 1, _index, _index + 1]) {
      if (i < 0 || i >= items.length) continue;
      final left = (i - _index) * _vp.width + _swipe;
      if (i == _index && transitioning && _vp != Size.zero) {
        slides.add(Positioned.fill(child: _transitionSlide(i, t)));
      } else {
        slides.add(Positioned(left: left, top: 0, width: _vp.width, height: _vp.height, child: _slide(i)));
      }
    }
    final pad = MediaQuery.paddingOf(context);
    final vc = _vc[_index];
    return Stack(children: [
      Positioned.fill(child: ColoredBox(color: Colors.black.withValues(alpha: bg))),
      Positioned.fill(
        child: Listener(
          onPointerSignal: _onSignal,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onScaleStart: _onScaleStart,
            onScaleUpdate: _onScaleUpdate,
            onScaleEnd: _onScaleEnd,
            onTapDown: (d) => _tapPos = d.localPosition,
            onTap: _onTap,
            onDoubleTapDown: (d) => _dblPos = d.localPosition,
            onDoubleTap: _onDoubleTap,
            child: ClipRect(child: Stack(children: slides)),
          ),
        ),
      ),
      // 顶栏：关闭、名字与计数
      Positioned(
        left: 0,
        right: 0,
        top: 0,
        child: _Bars(
          visible: barsOn,
          child: Container(
            padding: EdgeInsets.fromLTRB(8, pad.top + 6, 8, 18),
            decoration: const BoxDecoration(gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [Color(0x99000000), Color(0x00000000)])),
            child: Row(children: [
              _VwButton(icon: LucideIcons.x, label: '关闭', onTap: _close),
              const SizedBox(width: 8),
              Expanded(
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Text(items[_index].name, maxLines: 1, overflow: TextOverflow.ellipsis, textAlign: TextAlign.center, style: _barText.copyWith(fontWeight: FontWeight.w600)),
                  if (many)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text('${_index + 1} / ${items.length}', style: _barText.copyWith(fontSize: 12, color: Colors.white70, fontFeatures: const [FontFeature.tabularFigures()])),
                    ),
                ]),
              ),
              const SizedBox(width: 8),
              const SizedBox(width: 40),
            ]),
          ),
        ),
      ),
      // 两侧箭头（电脑）
      if (many && !_compact) ...[
        Positioned(
          left: 12,
          top: _vp.height / 2 - 22,
          child: _Bars(visible: barsOn && _index > 0, child: _VwButton(icon: LucideIcons.chevronLeft, label: '上一张', round: true, onTap: () => _go(_index - 1))),
        ),
        Positioned(
          right: 12,
          top: _vp.height / 2 - 22,
          child: _Bars(visible: barsOn && _index < items.length - 1, child: _VwButton(icon: LucideIcons.chevronRight, label: '下一张', round: true, onTap: () => _go(_index + 1))),
        ),
      ],
      // 视频控制条
      if (vc != null)
        Positioned(
          left: 12,
          right: 12,
          bottom: pad.bottom + 70,
          child: _Bars(visible: barsOn, child: Center(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 720), child: VideoControls(vc)))),
        ),
      // 底栏：保存、分享（手机）
      Positioned(
        left: 0,
        right: 0,
        bottom: 0,
        child: _Bars(
          visible: barsOn,
          child: Container(
            padding: EdgeInsets.fromLTRB(16, 18, 16, pad.bottom + 12),
            decoration: const BoxDecoration(gradient: LinearGradient(begin: Alignment.bottomCenter, end: Alignment.topCenter, colors: [Color(0x99000000), Color(0x00000000)])),
            child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              _VwPill(icon: LucideIcons.download, label: '保存', busy: _busy, onTap: () => _do(share: false)),
              if (isPhonePlatform) ...[const SizedBox(width: 12), _VwPill(icon: LucideIcons.share2, label: '分享', onTap: () => _do(share: true))],
            ]),
          ),
        ),
      ),
    ]);
  }

  static const _barText = TextStyle(color: Colors.white, fontSize: 14, decoration: TextDecoration.none, height: 1.3);

  /// 进入 / 退出时的一页：从对话里的缩略图位置放大到全屏位置（找不到缩略图时淡入）
  Widget _transitionSlide(int i, double t) {
    final it = items[i];
    final src = (i == widget.initial || _closing) ? it.source?.call() : null;
    final to = _closing ? (_closeFrom ?? _fit(i)) : _fit(i);
    if (it.kind == ViewerKind.video || src == null || src.isEmpty) {
      return Opacity(
        opacity: t,
        child: Transform.scale(scale: 0.94 + 0.06 * t, child: Stack(children: [Positioned.fromRect(rect: to, child: _content(i, cover: false))])),
      );
    }
    final r = Rect.lerp(src, to, t)!;
    return Stack(children: [
      Positioned.fromRect(
        rect: r,
        child: ClipRRect(borderRadius: BorderRadius.circular(10 * (1 - t)), child: _content(i, cover: true)),
      ),
    ]);
  }

  Widget _slide(int i) {
    final it = items[i];
    if (it.kind == ViewerKind.video) {
      final a = it.att!;
      Widget v = VideoSlide(
        att: a,
        active: i == _index,
        onReady: (vc, f) {
          if (!mounted) return;
          setState(() {
            _vc[i] = vc;
            _vf[i] = f;
          });
        },
        onGone: () {
          _vc.remove(i);
        },
      );
      if (i == _index && _drag != Offset.zero) {
        v = Transform.translate(offset: _drag, child: Transform.scale(scale: _dragScale, child: v));
      }
      return v;
    }
    final r = _fit(i);
    final z = _z[i];
    var s = z.s, o = z.o;
    if (i == _index) {
      s *= _dragScale;
      o += _drag;
    }
    return Stack(children: [
      Positioned.fromRect(
        rect: r,
        child: Transform(
          alignment: Alignment.center,
          transform: Matrix4.identity()
            ..translateByDouble(o.dx, o.dy, 0, 1)
            ..scaleByDouble(s, s, 1, 1),
          child: _content(i, cover: false),
        ),
      ),
    ]);
  }

  Widget _content(int i, {required bool cover}) {
    final it = items[i];
    final err = _err[i];
    if (err != null) return _Msg(icon: LucideIcons.circleAlert, text: err);
    switch (it.kind) {
      case ViewerKind.attachment:
      case ViewerKind.bytes:
      case ViewerKind.network:
        final p = _img[i];
        if (p == null) return const _Spinner();
        return Image(image: p, fit: cover ? BoxFit.cover : BoxFit.fill, gaplessPlayback: true, filterQuality: FilterQuality.medium);
      case ViewerKind.svg:
        if (_nat[i] == null) return const _Spinner();
        return SvgPicture.string(it.code!, fit: BoxFit.contain);
      case ViewerKind.diagram:
        final (d, _) = parseDiagram(it.code!);
        if (d == null) return const _Spinner();
        return FittedBox(fit: BoxFit.contain, child: _DiagramCard(d));
      case ViewerKind.video:
        return const _Msg(icon: LucideIcons.video, text: '');
    }
  }
}

/// 流程图在黑底上要有自己的底色（深浅跟随主题）
class _DiagramCard extends StatelessWidget {
  final Diagram d;
  const _DiagramCard(this.d);

  @override
  Widget build(BuildContext context) {
    final theme = diagramThemeOf(context);
    return DecoratedBox(
      decoration: BoxDecoration(color: theme.background, borderRadius: BorderRadius.circular(6)),
      child: DiagramView(diagram: d, theme: theme),
    );
  }
}

class _Spinner extends StatelessWidget {
  const _Spinner();

  @override
  Widget build(BuildContext context) => Center(
        child: SizedBox(
          width: 26,
          height: 26,
          child: CircularProgressIndicator(strokeWidth: 2.4, color: Colors.white70, value: TickerMode.valuesOf(context).enabled ? null : 0.7),
        ),
      );
}

class _Msg extends StatelessWidget {
  final IconData icon;
  final String text;
  const _Msg({required this.icon, required this.text});

  @override
  Widget build(BuildContext context) => Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, color: Colors.white70, size: 28),
          if (text.isNotEmpty) ...[
            const SizedBox(height: 10),
            Text(text, textAlign: TextAlign.center, style: const TextStyle(color: Colors.white, fontSize: 14, decoration: TextDecoration.none)),
          ],
        ]),
      );
}

/// 顶栏、底栏、箭头：拖动 / 进出时淡出
class _Bars extends StatelessWidget {
  final bool visible;
  final Widget child;
  const _Bars({required this.visible, required this.child});

  @override
  Widget build(BuildContext context) => IgnorePointer(
        ignoring: !visible,
        child: AnimatedOpacity(opacity: visible ? 1 : 0, duration: const Duration(milliseconds: 150), child: child),
      );
}

class _VwButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool round;
  const _VwButton({required this.icon, required this.label, required this.onTap, this.round = false});

  @override
  Widget build(BuildContext context) => Semantics(
        button: true,
        label: label,
        child: Tooltip(
          message: label,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onTap,
            child: MouseRegion(
              cursor: SystemMouseCursors.click,
              child: Container(
                width: round ? 44 : 40,
                height: round ? 44 : 40,
                decoration: BoxDecoration(color: Colors.white.withValues(alpha: round ? 0.14 : 0.0), shape: BoxShape.circle),
                child: Icon(icon, color: Colors.white, size: round ? 22 : 22),
              ),
            ),
          ),
        ),
      );
}

class _VwPill extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool busy;
  const _VwPill({required this.icon, required this.label, required this.onTap, this.busy = false});

  @override
  Widget build(BuildContext context) => Semantics(
        button: true,
        label: label,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: busy ? null : onTap,
          child: MouseRegion(
            cursor: SystemMouseCursors.click,
            child: Container(
              height: 38,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              decoration: BoxDecoration(color: Colors.white.withValues(alpha: 0.16), borderRadius: BorderRadius.circular(19)),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                if (busy)
                  SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white, value: TickerMode.valuesOf(context).enabled ? null : 0.7),
                  )
                else
                  Icon(icon, color: Colors.white, size: 17),
                const SizedBox(width: 7),
                Text(label, style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w500, decoration: TextDecoration.none)),
              ]),
            ),
          ),
        ),
      );
}
