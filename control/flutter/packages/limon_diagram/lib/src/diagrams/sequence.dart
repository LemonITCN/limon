// sequenceDiagram：解析与绘制。
import 'dart:math' as math;
import 'dart:ui' show Color, Offset, Rect, Size;

import '../diagram.dart';
import '../geometry.dart';
import '../scene.dart';
import '../source.dart';
import '../style.dart';
import '../text.dart';

class _Part {
  final String id;
  String label;
  bool actor;
  int? box;

  _Part(this.id, this.label, this.actor);
}

class _Box {
  final String label;
  final Color? color;
  final List<String> members = [];

  _Box(this.label, this.color);
}

sealed class _Ev {}

class _Msg extends _Ev {
  final String from, to, text;
  final bool dotted;
  final MarkerType end;
  final bool both;
  final bool activate, deactivate;
  int? number;

  _Msg(this.from, this.to, this.text, this.dotted, this.end, this.both, this.activate, this.deactivate);
}

class _Note extends _Ev {
  final String pos; // left / right / over
  final List<String> actors;
  final String text;

  _Note(this.pos, this.actors, this.text);
}

class _Act extends _Ev {
  final String actor;
  final bool on;

  _Act(this.actor, this.on);
}

class _BlockStart extends _Ev {
  final String type, label;
  final Color? color;

  _BlockStart(this.type, this.label, [this.color]);
}

class _BlockElse extends _Ev {
  final String label;

  _BlockElse(this.label);
}

class _BlockEnd extends _Ev {}

class SequenceModel extends DiagramModel {
  final Map<String, _Part> parts = {};
  final List<_Box> boxes = [];
  final List<_Ev> events = [];
  String? title;

  @override
  String get kind => 'sequence';

  @override
  bool get drawsOwnTitle => title != null;

  @override
  Scene build(RenderCtx ctx) => _SeqLayout(this, ctx).run();
}

SequenceModel parseSequence(Preprocessed pre) {
  final m = SequenceModel();
  var autonumber = false;
  var num = 1, step = 1;
  final blockStack = <String>[];
  int? curBox;
  _Part part(String id, {String? label, bool actor = false}) {
    final p = m.parts.putIfAbsent(id, () => _Part(id, id, actor));
    if (label != null) p.label = label;
    if (actor) p.actor = true;
    if (curBox != null && p.box == null) {
      p.box = curBox;
      m.boxes[curBox].members.add(id);
    }
    return p;
  }

  final msgRe = RegExp(r'^(.+?)\s*(<<-->>|<<->>|-->>|->>|-->|->|--x|-x|--\)|-\))\s*([+-]?)\s*([^:]+?)\s*(?::(.*))?$');
  for (final l in pre.lines.skip(1)) {
    final s = l.trimmed;
    if (s.isEmpty) continue;
    final kw = RegExp(r'^([A-Za-z]+)').firstMatch(s)?[1]?.toLowerCase() ?? '';
    switch (kw) {
      case 'participant':
      case 'actor':
      case 'create':
        var rest = s.substring(kw.length).trim();
        if (kw == 'create') {
          final m2 = RegExp(r'^(participant|actor)\s+(.*)$').firstMatch(rest);
          if (m2 == null) throw DiagramException('create 后面应为 participant 或 actor', l.no);
          final isActor = m2[1] == 'actor';
          rest = m2[2]!;
          _declare(rest, isActor, part, l.no);
          continue;
        }
        _declare(rest, kw == 'actor', part, l.no);
        continue;
      case 'destroy':
        continue;
      case 'autonumber':
        autonumber = !s.contains('off');
        final nums = RegExp(r'\d+').allMatches(s).map((e) => int.parse(e[0]!)).toList();
        if (nums.isNotEmpty) num = nums[0];
        if (nums.length > 1) step = nums[1];
        continue;
      case 'title':
        m.title = cleanLabel(s.substring(5).replaceFirst(RegExp(r'^\s*:'), '').trim());
        continue;
      case 'note':
        final nm = RegExp(r'^note\s+(left of|right of|over)\s+([^:]+?)\s*:\s*(.*)$', caseSensitive: false).firstMatch(s);
        if (nm == null) throw DiagramException('note 格式应为 Note right of A: 文字', l.no);
        final actors = nm[2]!.split(',').map((e) => e.trim()).toList();
        for (final a in actors) {
          part(a);
        }
        final pos = nm[1]!.toLowerCase().split(' ').first;
        m.events.add(_Note(pos, actors, cleanLabel(nm[3]!)));
        continue;
      case 'activate':
      case 'deactivate':
        final a = s.substring(kw.length).trim();
        part(a);
        m.events.add(_Act(a, kw == 'activate'));
        continue;
      case 'loop':
      case 'alt':
      case 'opt':
      case 'par':
      case 'critical':
      case 'break':
        if (s.length == kw.length || s[kw.length] == ' ') {
          blockStack.add(kw);
          m.events.add(_BlockStart(kw, cleanLabel(s.substring(kw.length).trim())));
          continue;
        }
      case 'rect':
        if (s.length == 4 || s[4] == ' ') {
          blockStack.add('rect');
          m.events.add(_BlockStart('rect', '', parseColor(s.substring(4).trim())));
          continue;
        }
      case 'else':
      case 'and':
      case 'option':
        if (s.length == kw.length || s[kw.length] == ' ') {
          if (blockStack.isEmpty) throw DiagramException('$kw 不在 alt / par / critical 块里', l.no);
          m.events.add(_BlockElse(cleanLabel(s.substring(kw.length).trim())));
          continue;
        }
      case 'end':
        if (s == 'end') {
          if (curBox != null && blockStack.isEmpty) {
            curBox = null;
            continue;
          }
          if (blockStack.isEmpty) throw DiagramException('多余的 end', l.no);
          blockStack.removeLast();
          m.events.add(_BlockEnd());
          continue;
        }
      case 'box':
        if (s.length == 3 || s[3] == ' ') {
          var rest = s.substring(3).trim();
          Color? color;
          final cm = RegExp(r'^(rgba?\([^)]*\)|#[0-9a-fA-F]{3,8}|[A-Za-z]+)\b\s*(.*)$').firstMatch(rest);
          if (cm != null) {
            final c = cm[1]!.toLowerCase() == 'transparent' ? const Color(0x00000000) : parseColor(cm[1]);
            if (c != null) {
              color = c;
              rest = cm[2]!;
            }
          }
          m.boxes.add(_Box(cleanLabel(rest), color));
          curBox = m.boxes.length - 1;
          continue;
        }
      case 'links':
      case 'link':
      case 'properties':
      case 'details':
        continue;
    }
    if (s.startsWith('accTitle') || s.startsWith('accDescr')) continue;
    final mm = msgRe.firstMatch(s);
    if (mm == null) throw DiagramException('无法识别「$s」，消息应写成 A->>B: 文字', l.no);
    final from = mm[1]!.trim(), arrow = mm[2]!, mod = mm[3]!, to = mm[4]!.trim();
    part(from);
    part(to);
    final dotted = arrow.contains('--');
    final end = arrow.endsWith('>>')
        ? MarkerType.arrow
        : arrow.endsWith('x')
            ? MarkerType.cross
            : arrow.endsWith(')')
                ? MarkerType.openArrow
                : MarkerType.none;
    final msg = _Msg(from, to, cleanLabel(mm[5] ?? ''), dotted, end, arrow.startsWith('<<'), mod == '+', mod == '-');
    if (autonumber) {
      msg.number = num;
      num += step;
    }
    m.events.add(msg);
  }
  if (blockStack.isNotEmpty) {
    throw DiagramException('${blockStack.last} 块缺少 end', pre.lines.last.no);
  }
  return m;
}

void _declare(String rest, bool actor, _Part Function(String, {String? label, bool actor}) part, int line) {
  rest = rest.replaceFirst(RegExp(r'@\{.*\}\s*$'), '').trim();
  final am = RegExp(r'^(.+?)\s+as\s+(.+)$').firstMatch(rest);
  if (am != null) {
    part(unquote(am[1]!), label: cleanLabel(unquote(am[2]!)), actor: actor);
  } else {
    if (rest.isEmpty) throw DiagramException('participant 后面缺少名字', line);
    part(unquote(rest), label: cleanLabel(unquote(rest)), actor: actor);
  }
}

class _Frame {
  final _BlockStart start;
  final double top;
  final List<(double, String)> sections = [];
  double minX = double.infinity, maxX = -double.infinity;
  final int depth;

  _Frame(this.start, this.top, this.depth);
}

class _SeqLayout {
  final SequenceModel m;
  final RenderCtx ctx;
  final List<SceneItem> back = [], mid = [], front = [];

  _SeqLayout(this.m, this.ctx);

  Scene run() {
    final t = ctx.theme;
    final fs = ctx.fs;
    final ids = m.parts.keys.toList();
    if (ids.isEmpty) return Scene(const [], const Size(10, 10), t.background);
    final index = {for (var i = 0; i < ids.length; i++) ids[i]: i};
    final labels = [for (final id in ids) ctx.text(m.parts[id]!.label, maxWidth: fs * 12)];
    final boxW = [for (final l in labels) math.max(l.width + 24, fs * 6)];
    var boxH = 0.0;
    for (var i = 0; i < ids.length; i++) {
      final h = m.parts[ids[i]]!.actor ? 44 + labels[i].height + 6 : labels[i].height + 22;
      boxH = math.max(boxH, math.max(h, 40));
    }

    // 水平间距
    final gaps = List<double>.filled(math.max(0, ids.length - 1), 0);
    for (var i = 0; i < gaps.length; i++) {
      gaps[i] = (boxW[i] + boxW[i + 1]) / 2 + fs * 2.5;
    }
    final cons = <(int, int, double)>[];
    var extraRight = 0.0, extraLeft = 0.0;
    for (final e in m.events) {
      if (e is _Msg) {
        final a = index[e.from]!, b = index[e.to]!;
        final tw = ctx.text(e.text, maxWidth: fs * 22).width + (e.number != null ? 26 : 0);
        if (a == b) {
          if (a < ids.length - 1) {
            cons.add((a, a + 1, tw + 50 + boxW[a + 1] / 2 * 0));
          } else {
            extraRight = math.max(extraRight, tw + 50 - boxW[a] / 2);
          }
        } else {
          cons.add((math.min(a, b), math.max(a, b), tw + 40));
        }
      } else if (e is _Note) {
        final nw = ctx.text(e.text, maxWidth: fs * 16).width + 24;
        final a = index[e.actors.first]!;
        if (e.pos == 'right') {
          if (a < ids.length - 1) {
            cons.add((a, a + 1, nw + 20));
          } else {
            extraRight = math.max(extraRight, nw + 15 - boxW[a] / 2);
          }
        } else if (e.pos == 'left') {
          if (a > 0) {
            cons.add((a - 1, a, nw + 20));
          } else {
            extraLeft = math.max(extraLeft, nw + 15 - boxW[a] / 2);
          }
        } else if (e.actors.length > 1) {
          final b = index[e.actors.last]!;
          if (a != b) cons.add((math.min(a, b), math.max(a, b), nw - 40));
        }
      }
    }
    cons.sort((x, y) => (x.$2 - x.$1).compareTo(y.$2 - y.$1));
    for (final (a, b, need) in cons) {
      var cur = 0.0;
      for (var k = a; k < b; k++) {
        cur += gaps[k];
      }
      if (cur < need) {
        final add = (need - cur) / (b - a);
        for (var k = a; k < b; k++) {
          gaps[k] += add;
        }
      }
    }
    final cx = <double>[];
    var x0 = math.max(boxW[0] / 2, extraLeft + boxW[0] / 2) + 4;
    for (var i = 0; i < ids.length; i++) {
      cx.add(i == 0 ? x0 : cx[i - 1] + gaps[i - 1]);
    }
    var width = cx.last + boxW.last / 2 + math.max(extraRight, 0) + 4;

    // 标题与分组框留出顶部空间
    var top = 0.0;
    TextBlock? titleTb;
    if (m.title != null && m.title!.isNotEmpty) {
      titleTb = ctx.text(m.title!, size: fs * 1.25, bold: true);
      top += titleTb.height + 14;
    }
    final hasBoxes = m.boxes.isNotEmpty;
    final boxLabelH = hasBoxes ? ctx.m.lineHeight(fs) + 10 : 0.0;
    if (hasBoxes) {
      top += boxLabelH;
      x0 += 10;
      for (var i = 0; i < cx.length; i++) {
        cx[i] += 10;
      }
      width += 20;
    }

    var y = top + boxH + 24;
    final active = {for (final id in ids) id: <double>[]};
    final activations = <(int, double, double, int)>[];
    final frames = <_Frame>[];
    final done = <_Frame>[];
    double? lastMsgY;

    double edgeX(String id, double towards) {
      final st = active[id]!;
      final c = cx[index[id]!];
      if (st.isEmpty) return c;
      final off = (st.length - 1) * 5.0;
      return towards >= c ? c + off + 5 : c + off - 5;
    }

    void touch(double a, double b) {
      for (final f in frames) {
        f.minX = math.min(f.minX, math.min(a, b));
        f.maxX = math.max(f.maxX, math.max(a, b));
      }
    }

    final lineColor = t.line;
    for (final e in m.events) {
      switch (e) {
        case _Msg():
          final a = index[e.from]!, b = index[e.to]!;
          final tb = ctx.text(e.text, maxWidth: fs * 22);
          if (a == b) {
            y += tb.height + 6;
            final x = edgeX(e.from, cx[a] + 1);
            final ly = y;
            if (!tb.isEmpty) front.add(tb.at(x + 8 + (e.number != null ? 22 : 0), ly - 4, t.text, align: TextAlignH.left, anchor: TextAnchorV.bottom));
            final p = PathData()
              ..moveTo(x, ly)
              ..cubicTo(x + 50, ly - 6, x + 50, ly + 30, x + 1, ly + 24);
            mid.add(ShapeItem(p, stroke: lineColor, strokeWidth: 1.3, dash: e.dotted ? const [4, 3] : null));
            mid.addAll(marker(e.end, Offset(x + 1, ly + 24), const Offset(-1, -0.15), lineColor, fill: t.background));
            if (e.number != null) _number(e.number!, Offset(x, ly));
            touch(x, x + 60 + tb.width);
            lastMsgY = ly;
            y += 34;
          } else {
            y += tb.height + 6;
            final ly = y;
            final x1 = edgeX(e.from, cx[b]);
            if (e.activate) active[e.to]!.add(ly);
            final x2 = edgeX(e.to, cx[a]);
            if (e.deactivate && active[e.from]!.isNotEmpty) {
              final st = active[e.from]!.removeLast();
              activations.add((a, st, ly, active[e.from]!.length));
            }
            final dir = x2 > x1 ? 1.0 : -1.0;
            var pts = [Offset(x1, ly), Offset(x2, ly)];
            final inset = e.end == MarkerType.arrow ? 7.0 : 0.0;
            pts = shortenEnd(pts, inset);
            if (e.both) pts = shortenStart(pts, 7);
            mid.add(ShapeItem(PathData.polyline(pts), stroke: lineColor, strokeWidth: 1.3, dash: e.dotted ? const [4, 3] : null));
            mid.addAll(marker(e.end, Offset(x2, ly), Offset(dir, 0), lineColor, fill: t.background));
            if (e.both) mid.addAll(marker(MarkerType.arrow, Offset(x1, ly), Offset(-dir, 0), lineColor));
            if (!tb.isEmpty) front.add(tb.at((x1 + x2) / 2, ly - 4, t.text, anchor: TextAnchorV.bottom));
            if (e.number != null) _number(e.number!, Offset(x1, ly));
            touch(x1, x2);
            lastMsgY = ly;
            y += 14;
          }
        case _Note():
          final tb = ctx.text(e.text, maxWidth: fs * 16);
          final a = index[e.actors.first]!;
          final nw = tb.width + 20, nh = tb.height + 14;
          Rect r;
          y += 6;
          if (e.pos == 'right') {
            r = Rect.fromLTWH(cx[a] + 12, y, nw, nh);
          } else if (e.pos == 'left') {
            r = Rect.fromLTWH(cx[a] - 12 - nw, y, nw, nh);
          } else {
            final b = index[e.actors.last]!;
            final l = math.min(cx[a], cx[b]) - 25, rr = math.max(cx[a], cx[b]) + 25;
            final w = math.max(rr - l, nw);
            r = Rect.fromLTWH((l + rr) / 2 - w / 2, y, w, nh);
          }
          front.add(ShapeItem(PathData.rect(r, radius: 2), fill: t.noteFill, stroke: t.noteStroke, strokeWidth: 1));
          front.add(tb.at(r.center.dx, r.center.dy, t.noteText));
          touch(r.left, r.right);
          y += nh + 10;
        case _Act():
          final ay = lastMsgY ?? y;
          if (e.on) {
            active[e.actor]!.add(ay);
          } else if (active[e.actor]!.isNotEmpty) {
            final st = active[e.actor]!.removeLast();
            activations.add((index[e.actor]!, st, math.max(ay, st + 10), active[e.actor]!.length));
          }
        case _BlockStart():
          y += 8;
          final f = _Frame(e, y, frames.length);
          frames.add(f);
          final lb = e.type == 'rect' ? null : ctx.text(e.label.isEmpty ? '' : '[${e.label}]', maxWidth: fs * 24);
          f.sections.add((y, e.label));
          y += e.type == 'rect' ? 6 : math.max(ctx.m.lineHeight(fs), lb?.height ?? 0) + 14;
        case _BlockElse():
          if (frames.isEmpty) break;
          y += 6;
          final lb = ctx.text('[${e.label}]', maxWidth: fs * 24);
          frames.last.sections.add((y, e.label));
          y += lb.height + 12;
        case _BlockEnd():
          final f = frames.removeLast();
          y += 8;
          // 外层框要包住内层
          if (f.minX == double.infinity) {
            f.minX = cx.first;
            f.maxX = cx.last;
          }
          for (final o in frames) {
            o.minX = math.min(o.minX, f.minX - 10);
            o.maxX = math.max(o.maxX, f.maxX + 10);
          }
          done.add(f..sections.add((y, '')));
          y += 4;
      }
    }
    // 没收尾的激活条画到底
    for (final id in ids) {
      while (active[id]!.isNotEmpty) {
        final st = active[id]!.removeLast();
        activations.add((index[id]!, st, y, active[id]!.length));
      }
    }
    y += 16;
    final bottomY = y;
    final height = bottomY + boxH + 4;

    // 分组框
    for (final bx in m.boxes) {
      if (bx.members.isEmpty) continue;
      final is_ = bx.members.map((id) => index[id]!).toList();
      final l = cx[is_.reduce(math.min)] - boxW[is_.reduce(math.min)] / 2 - 8;
      final r = cx[is_.reduce(math.max)] + boxW[is_.reduce(math.max)] / 2 + 8;
      final rect = Rect.fromLTRB(l, top - boxLabelH, r, height - 2);
      back.add(ShapeItem(PathData.rect(rect, radius: 4),
          fill: bx.color ?? (t.isDark ? const Color(0x10FFFFFF) : const Color(0x08000000)), stroke: t.clusterStroke, strokeWidth: 1));
      if (bx.label.isNotEmpty) back.add(ctx.text(bx.label, bold: true).at(rect.center.dx, rect.top + 5, t.clusterText, anchor: TextAnchorV.top));
    }

    // rect 背景、框
    for (final f in done) {
      final endY = f.sections.last.$1;
      final pad = 14.0 - f.depth * 2;
      final rect = Rect.fromLTRB(f.minX - pad - 6, f.top, f.maxX + pad + 6, endY);
      if (f.start.type == 'rect') {
        back.add(ShapeItem(PathData.rect(rect, radius: 2),
            fill: f.start.color ?? (t.isDark ? const Color(0x18FFFFFF) : const Color(0x0F000000))));
        continue;
      }
      front.insert(0, ShapeItem(PathData.rect(rect), stroke: t.nodeStroke, strokeWidth: 1.2));
      final tag = ctx.text(f.start.type, bold: true, size: fs * 0.9);
      final tw = tag.width + 14, th = tag.height + 6;
      final tagPath = PathData.polygon([
        rect.topLeft,
        Offset(rect.left + tw + 6, rect.top),
        Offset(rect.left + tw + 6, rect.top + th - 6),
        Offset(rect.left + tw, rect.top + th),
        Offset(rect.left, rect.top + th),
      ]);
      front.add(ShapeItem(tagPath, fill: t.nodeFill, stroke: t.nodeStroke, strokeWidth: 1.2));
      front.add(tag.at(rect.left + (tw + 6) / 2, rect.top + th / 2, t.nodeText));
      for (var k = 0; k < f.sections.length - 1; k++) {
        final (sy, label) = f.sections[k];
        if (k > 0) {
          front.add(ShapeItem(PathData.line(Offset(rect.left, sy), Offset(rect.right, sy)),
              stroke: t.nodeStroke, strokeWidth: 1.2, dash: const [4, 3]));
        }
        if (label.isNotEmpty) {
          final lb = ctx.text('[$label]', maxWidth: fs * 24);
          final cxm = k == 0 ? math.max(rect.center.dx, rect.left + tw + 12 + lb.width / 2) : rect.center.dx;
          front.add(lb.at(cxm, sy + (k == 0 ? th / 2 : lb.height / 2 + 5), t.text));
        }
      }
    }

    // 生命线
    final life = <SceneItem>[];
    for (var i = 0; i < ids.length; i++) {
      life.add(ShapeItem(PathData.line(Offset(cx[i], top + boxH), Offset(cx[i], bottomY)),
          stroke: t.isDark ? const Color(0xFF4A5058) : const Color(0xFFC4C9CF), strokeWidth: 1));
    }
    // 激活条
    final acts = <SceneItem>[];
    for (final (i, a, b, depth) in activations) {
      final r = Rect.fromLTRB(cx[i] - 5 + depth * 5, a, cx[i] + 5 + depth * 5, math.max(b, a + 8));
      acts.add(ShapeItem(PathData.rect(r), fill: t.activationFill, stroke: t.nodeStroke, strokeWidth: 1));
    }
    // 参与者（上下各一份）
    final heads = <SceneItem>[];
    for (var i = 0; i < ids.length; i++) {
      for (final yy in [top, bottomY]) {
        heads.addAll(_participant(m.parts[ids[i]]!, labels[i], cx[i], yy, boxW[i], boxH));
      }
    }
    final items = <SceneItem>[
      if (titleTb != null) titleTb.at(width / 2, titleTb.height / 2 + 2, t.text),
      ...back,
      ...life,
      ...acts,
      ...mid,
      ...front,
      ...heads,
    ];
    return Scene(items, Size(width, height), t.background);
  }

  void _number(int n, Offset at) {
    final t = ctx.theme;
    final tb = ctx.text('$n', size: ctx.fs * 0.75, bold: true);
    final r = math.max(9.0, tb.width / 2 + 4);
    front.add(ShapeItem(PathData.circle(at, r), fill: t.text, stroke: t.text));
    front.add(tb.at(at.dx, at.dy, t.background));
  }

  List<SceneItem> _participant(_Part p, TextBlock label, double cx, double top, double w, double h) {
    final t = ctx.theme;
    if (p.actor) {
      final c = t.nodeStroke;
      final hx = cx, hy = top + 9;
      return [
        ShapeItem(PathData.circle(Offset(hx, hy), 8), fill: t.nodeFill, stroke: c, strokeWidth: 1.5),
        ShapeItem(PathData.line(Offset(hx, hy + 8), Offset(hx, hy + 26)), stroke: c, strokeWidth: 1.5),
        ShapeItem(PathData.line(Offset(hx - 12, hy + 14), Offset(hx + 12, hy + 14)), stroke: c, strokeWidth: 1.5),
        ShapeItem(PathData.polyline([Offset(hx - 10, hy + 38), Offset(hx, hy + 26), Offset(hx + 10, hy + 38)]),
            stroke: c, strokeWidth: 1.5),
        label.at(cx, top + 44 + 3, t.nodeText, anchor: TextAnchorV.top),
      ];
    }
    final r = Rect.fromLTWH(cx - w / 2, top, w, h);
    return [
      ShapeItem(PathData.rect(r, radius: 4), fill: t.nodeFill, stroke: t.nodeStroke, strokeWidth: 1.2),
      label.at(cx, r.center.dy, t.nodeText),
    ];
  }
}

