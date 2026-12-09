// 对外入口：Diagram.parse / layout / toPng / toSvg，以及 DiagramView 控件。
import 'dart:collection';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

import 'render.dart';
import 'scene.dart';
import 'source.dart';
import 'text.dart';
import 'theme.dart';
import 'diagrams/registry.dart';

/// 各类图的解析结果都实现这个接口：给定配色与测量器产出 Scene。
abstract class DiagramModel {
  /// 图的种类，如 flowchart、sequence。
  String get kind;

  /// 自己画了标题（front matter 的 title 不用再加）。
  bool get drawsOwnTitle => false;

  Scene build(RenderCtx ctx);
}

class RenderCtx {
  final DiagramTheme theme;
  final TextMeasurer m;

  RenderCtx(this.theme, this.m);

  double get fs => theme.fontSize;

  TextBlock text(String s, {double? size, double maxWidth = 0, bool bold = false, bool italic = false}) =>
      m.block(s, size ?? fs, maxWidth: maxWidth, bold: bold, italic: italic);
}

/// 布局结果：可直接绘制。
class DiagramLayout {
  final Scene scene;
  final DiagramTheme theme;
  final TextMeasurer _measurer;
  SceneRenderer? _renderer;

  DiagramLayout._(this.scene, this.theme, this._measurer);

  Size get size => scene.size;

  void paint(Canvas canvas, {bool background = false}) {
    (_renderer ??= SceneRenderer(scene, _measurer)).paint(canvas, background: background);
  }
}

class Diagram {
  final String source;
  final DiagramModel model;
  final Preprocessed _pre;
  final LinkedHashMap<DiagramTheme, DiagramLayout> _layouts = LinkedHashMap();

  Diagram._(this.source, this.model, this._pre);

  /// 图的种类：flowchart / sequence / class / state / er / gantt / pie / mindmap / timeline / journey / quadrant / gitGraph。
  String get kind => model.kind;

  /// `%%{init}%%` 或 front matter 里指定的主题名。
  String? get themeName => _pre.theme;

  String? get title => _pre.title;

  static final LinkedHashMap<String, Diagram> _parseCache = LinkedHashMap();

  /// 解析 mermaid 源码。不认识的图或语法错误抛 [DiagramException]（含行号）。
  /// 同一源码重复解析直接复用（连同已算好的布局）。
  static Diagram parse(String source) {
    final hit = _parseCache.remove(source);
    if (hit != null) {
      _parseCache[source] = hit;
      return hit;
    }
    final pre = preprocess(source);
    if (pre.lines.isEmpty) throw const DiagramException('图的内容是空的');
    final model = parseModel(pre);
    final d = Diagram._(source, model, pre);
    _parseCache[source] = d;
    while (_parseCache.length > 48) {
      _parseCache.remove(_parseCache.keys.first);
    }
    return d;
  }

  /// 按主题布局；同一主题只算一次。
  DiagramLayout layout(DiagramTheme theme) {
    final hit = _layouts.remove(theme);
    if (hit != null) {
      _layouts[theme] = hit;
      return hit;
    }
    final eff = theme.applyInit(_pre.theme, _pre.themeVars);
    final m = TextMeasurer(eff.textStyle);
    final ctx = RenderCtx(eff, m);
    var scene = model.build(ctx);
    if (_pre.title != null && _pre.title!.isNotEmpty && !model.drawsOwnTitle) {
      scene = _withTitle(scene, _pre.title!, ctx);
    }
    scene = _pad(scene, 8);
    final l = DiagramLayout._(scene, eff, m);
    _layouts[theme] = l;
    while (_layouts.length > 4) {
      _layouts.remove(_layouts.keys.first);
    }
    return l;
  }

  /// 渲染成 PNG 字节（带背景色）。
  Future<Uint8List> toPng(DiagramTheme theme, {double pixelRatio = 2, bool transparent = false}) async {
    final l = layout(theme);
    final rec = ui.PictureRecorder();
    final canvas = Canvas(rec);
    canvas.scale(pixelRatio);
    l.paint(canvas, background: !transparent);
    final pic = rec.endRecording();
    final w = math.max(1, (l.size.width * pixelRatio).ceil()), h = math.max(1, (l.size.height * pixelRatio).ceil());
    final img = await pic.toImage(w, h);
    final data = await img.toByteData(format: ui.ImageByteFormat.png);
    img.dispose();
    pic.dispose();
    return data!.buffer.asUint8List();
  }

  /// 导出 SVG 文本。
  String toSvg(DiagramTheme theme, {bool background = true}) {
    final l = layout(theme);
    return sceneToSvg(l.scene, l.theme.textStyle, background: background);
  }
}

Scene _withTitle(Scene s, String title, RenderCtx ctx) {
  final tb = ctx.text(cleanLabel(title), size: ctx.fs * 1.3, bold: true);
  final th = tb.height + 12;
  final w = math.max(s.size.width, tb.width + 16);
  final dx = (w - s.size.width) / 2;
  return Scene([
    tb.at(w / 2, tb.height / 2 + 2, ctx.theme.text),
    for (final it in s.items) it.translated(dx, th),
  ], Size(w, s.size.height + th), s.background);
}

Scene _pad(Scene s, double p) => Scene(
      [for (final it in s.items) it.translated(p, p)],
      Size(s.size.width + 2 * p, s.size.height + 2 * p),
      s.background,
    );

/// 按内容固有尺寸绘制图；外面可以包 InteractiveViewer 缩放。
class DiagramView extends StatelessWidget {
  final Diagram diagram;
  final DiagramTheme theme;

  /// 是否画背景色（默认透明，跟随外层）。
  final bool paintBackground;

  const DiagramView({super.key, required this.diagram, required this.theme, this.paintBackground = false});

  @override
  Widget build(BuildContext context) {
    final l = diagram.layout(theme);
    return CustomPaint(size: l.size, painter: _DiagramPainter(l, paintBackground));
  }
}

class _DiagramPainter extends CustomPainter {
  final DiagramLayout layout;
  final bool background;

  _DiagramPainter(this.layout, this.background);

  @override
  void paint(Canvas canvas, Size size) => layout.paint(canvas, background: background);

  @override
  bool shouldRepaint(_DiagramPainter old) => old.layout != layout || old.background != background;
}
