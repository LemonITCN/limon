/// 选择、表单、确认、卡片、统计、键值、提示、进度、步骤、清单、时间线（与旧渲染器 ui/components.ts 同行为）。
library;

import 'dart:math' as math;

import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';

import '../../models/models.dart';
import '../../ui/widgets.dart';
import '../../viewer/viewer.dart';
import '../attachments.dart' show AttachmentImage;
import '../message_text.dart';
import 'ui_common.dart';
import 'ui_dates.dart';
import 'ui_form.dart';

Widget uiMd(BuildContext context, String text, {double? fontSize, Color? color}) =>
    ChatMarkdown(text, fontSize: fontSize ?? 14, color: color, lineHeight: 1.55);

// ---------------- choice ----------------

Widget uiChoice(BuildContext context, UiCtx k) {
  final c = k.c;
  final v = k.view;
  final ans = k.answered ? k.answer : null;
  final sel = ans != null ? jStrList(ans['selected']) : v.sel;
  final otherOn = ans != null ? jStr(ans['other']).isNotEmpty : v.otherOn;
  if (ans != null && v.other.text.isEmpty) v.other.text = jStr(ans['other']);
  final multi = jBool(c['multiple']);
  final min = jInt(c['min']), max = jInt(c['max']);
  final opts = arrOf(c['options']);

  void tap(String val) {
    if (!multi) {
      v.sel = [val];
      v.otherOn = false;
      k.submit({'selected': [val], 'other': ''});
      return;
    }
    if (v.sel.contains(val)) {
      v.sel.remove(val);
    } else {
      final count = v.sel.length + (v.otherOn ? 1 : 0);
      if (max > 0 && count >= max) {
        v.error = '最多选 $max 项';
        k.refresh();
        return;
      }
      v.sel.add(val);
    }
    v.error = '';
    k.refresh();
  }

  void tapOther() {
    if (!multi) {
      v.sel = [];
    } else if (!v.otherOn && max > 0 && v.sel.length >= max) {
      v.error = '最多选 $max 项';
      k.refresh();
      return;
    }
    v.otherOn = !v.otherOn;
    v.error = '';
    k.refresh();
  }

  void submit() {
    final other = v.other.text.trim();
    final n = v.sel.length + (v.otherOn ? 1 : 0);
    String err = '';
    if (v.otherOn && other.isEmpty) {
      err = '请填写「其他」的内容';
    } else if (n == 0) {
      err = '请至少选一项';
    } else if (multi && min > 0 && n < min) {
      err = '至少选 $min 项';
    } else if (multi && max > 0 && n > max) {
      err = '最多选 $max 项';
    }
    if (err.isNotEmpty) {
      v.error = err;
      k.refresh();
      return;
    }
    final order = [for (final o in opts) jStr(o['value'])];
    final selected = [...v.sel]..sort((a, b) => order.indexOf(a).compareTo(order.indexOf(b)));
    k.submit({'selected': selected, 'other': v.otherOn ? other : ''});
  }

  final children = <Widget>[
    for (final o in opts)
      _Opt(
        on: sel.contains(jStr(o['value'])),
        radio: !multi,
        label: jStr(o['label']),
        desc: jStr(o['description']),
        live: k.live,
        onTap: () => tap(jStr(o['value'])),
      ),
    if (jBool(c['allow_other'])) _Opt(on: otherOn, radio: !multi, label: '其他', live: k.live, onTap: tapOther),
    if (jBool(c['allow_other']) && otherOn)
      Padding(
        padding: const EdgeInsets.only(left: 40),
        child: UiInput(controller: v.other, placeholder: '请填写', enabled: k.live, autofocus: k.live, onSubmitted: (_) => submit()),
      ),
  ];
  final needSubmit = multi || otherOn;
  String? lim;
  if (multi && (min > 0 || max > 0)) {
    lim = min > 0 && max > 0 ? (min == max ? '选 $min 项' : '选 $min–$max 项') : min > 0 ? '至少选 $min 项' : '最多选 $max 项';
  }
  return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
    if (jStr(c['question']).isNotEmpty) Padding(padding: const EdgeInsets.only(bottom: 12), child: uiMd(context, jStr(c['question']))),
    for (var i = 0; i < children.length; i++) ...[if (i > 0) const SizedBox(height: 6), children[i]],
    if ((k.live || (v.pending && needSubmit)) && needSubmit)
      UiFoot(hint: lim, children: [UiButton(jStr(c['submit_label'], '确定'), kind: UiBtnKind.primary, pending: v.pending, onTap: k.live ? submit : null)]),
  ]);
}

class _Opt extends StatelessWidget {
  final bool on;
  final bool radio;
  final String label;
  final String desc;
  final bool live;
  final VoidCallback onTap;
  const _Opt({required this.on, required this.radio, required this.label, this.desc = '', required this.live, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    return Opacity(
      opacity: !live && !on ? 0.6 : 1,
      child: Pressable(
        onTap: live ? onTap : null,
        builder: (context, hovered, pressed) {
          final border = on ? c.accent : (hovered && live ? Color.lerp(c.divider, c.accent, 0.6)! : c.divider);
          final bg = on ? uiTint(c, c.primary, 0.12) : (hovered && live ? c.bg2 : c.bg);
          return Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
            decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(10), border: Border.all(color: border)),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Padding(padding: const EdgeInsets.only(top: 2), child: OptMark(on, radio: radio)),
              const SizedBox(width: 10),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(label, style: TextStyle(fontSize: 14, height: 1.45, color: c.text, fontWeight: FontWeight.w500)),
                  if (desc.isNotEmpty) Text(desc, style: TextStyle(fontSize: 12, height: 1.45, color: c.text2)),
                ]),
              ),
            ]),
          );
        },
      ),
    );
  }
}

// ---------------- confirm ----------------

Widget uiConfirm(BuildContext context, UiCtx k) {
  final c = k.c;
  final ans = k.answered ? k.answer : null;
  final chosen = ans != null ? (jBool(ans['confirmed']) ? '1' : '0') : (k.view.pending && k.view.sel.isNotEmpty ? k.view.sel.first : '');
  Widget b(String v, String label, UiBtnKind kind) {
    final on = chosen == v;
    return UiButton(label,
        kind: kind,
        chosen: on && !k.view.pending,
        pending: on && k.view.pending,
        faded: chosen.isNotEmpty && !on,
        onTap: k.live
            ? () {
                k.view.sel = [v];
                k.submit({'confirmed': v == '1'});
              }
            : null);
  }

  return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
    if (jStr(c['message']).isNotEmpty) uiMd(context, jStr(c['message'])),
    UiFoot(children: [
      b('0', jStr(c['cancel_label'], '取消'), UiBtnKind.secondary),
      b('1', jStr(c['confirm_label'], '确认'), jBool(c['danger']) ? UiBtnKind.danger : UiBtnKind.primary),
    ]),
  ]);
}

// ---------------- card / cards ----------------

class UiCard extends StatelessWidget {
  final Json card;
  final int idx;
  final UiCtx k;
  const UiCard(this.card, this.idx, this.k, {super.key});

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    final ans = k.answered ? k.answer : null;
    final pendingBtn = k.view.pending ? k.view.sel : null;
    final chosenCard = ans != null ? jInt(ans['card']) == idx : (pendingBtn != null && pendingBtn.length > 1 && pendingBtn[1] == '$idx');
    final chosenBtn = ans != null ? (chosenCard ? jStr(ans['button']) : '') : (chosenCard && pendingBtn != null ? pendingBtn[0] : '');
    final col = uiColor(card['color']);
    final ic = uiIcon(card['icon']);
    final title = jStr(card['title']), sub = jStr(card['subtitle']);
    final att = jStr(card['attachment']);
    final fields = arrOf(card['fields']);
    final links = arrOf(card['links']).where((l) => isHttpUrl(l['url'])).toList();
    final btns = arrOf(card['buttons']);
    final marked = chosenCard && (ans != null || pendingBtn != null);
    final dim = (k.answered || k.view.pending) && !chosenCard;
    final pad = k.compact ? 12.0 : 14.0;
    final parts = <Widget>[];
    if (title.isNotEmpty || sub.isNotEmpty || ic != null) {
      parts.add(Row(children: [
        if (ic != null) ...[
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(color: uiTint(c, col, c.dark ? 0.22 : 0.14), borderRadius: BorderRadius.circular(10)),
            child: Icon(ic, size: 19, color: uiFg(c, col)),
          ),
          const SizedBox(width: 10),
        ],
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            if (title.isNotEmpty) Text(title, style: TextStyle(fontSize: c.body, fontWeight: FontWeight.w600, height: 1.35, color: c.text)),
            if (sub.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 1), child: Text(sub, style: TextStyle(fontSize: 13, color: c.text2))),
          ]),
        ),
      ]));
    }
    final body = jStr(card['body']);
    if (body.isNotEmpty) parts.add(uiMd(context, body, fontSize: 14));
    if (fields.isNotEmpty) {
      parts.add(LayoutBuilder(builder: (context, cons) {
        final cols = math.max(1, ((cons.maxWidth + 14) / (110 + 14)).floor());
        final w = (cons.maxWidth - 14 * (cols - 1)) / cols;
        return Wrap(spacing: 14, runSpacing: 8, children: [
          for (final f in fields)
            SizedBox(
              width: w,
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(jStr(f['label']), style: TextStyle(fontSize: 12, color: c.text2)),
                Text(jStr(f['value']), style: TextStyle(fontSize: 14, color: c.text)),
              ]),
            ),
        ]);
      }));
    }
    if (links.isNotEmpty) {
      parts.add(Wrap(spacing: 14, runSpacing: 4, children: [
        for (final l in links)
          Pressable(
            onTap: () => openExternalLink(jStr(l['url'])),
            builder: (context, hovered, pressed) => Row(mainAxisSize: MainAxisSize.min, children: [
              Text(jStr(l['label'], jStr(l['url'])),
                  style: TextStyle(fontSize: 13, color: c.accent, decoration: hovered ? TextDecoration.underline : null, decorationColor: c.accent)),
              const SizedBox(width: 4),
              Icon(LucideIcons.externalLink, size: 12, color: c.accent),
            ]),
          ),
      ]));
    }
    if (btns.isNotEmpty && k.interactive) {
      parts.add(Padding(
        padding: const EdgeInsets.only(top: 2),
        child: Wrap(spacing: 8, runSpacing: 8, children: [
          for (final b in btns)
            UiButton(
              jStr(b['label']),
              kind: jBool(b['primary']) ? UiBtnKind.primary : UiBtnKind.secondary,
              chosen: chosenBtn == jStr(b['value']) && !k.view.pending,
              pending: chosenBtn == jStr(b['value']) && k.view.pending,
              faded: chosenBtn.isNotEmpty && chosenBtn != jStr(b['value']),
              onTap: k.live
                  ? () {
                      k.view.sel = [jStr(b['value']), '$idx'];
                      k.submit({'button': jStr(b['value']), 'card': idx});
                    }
                  : null,
            ),
        ]),
      ));
    }
    Widget? img;
    if (att.isNotEmpty) {
      final a = Attachment(id: att, name: title.isEmpty ? '图片' : title, mime: 'image/png');
      img = Builder(
        builder: (bc) => Pressable(
          onTap: () => openViewer(bc, [ViewerItem.attachment(a, source: () => globalRectOf(bc))], 0),
          builder: (context, hovered, pressed) => Container(
            constraints: const BoxConstraints(minHeight: 120, maxHeight: 240),
            width: double.infinity,
            color: c.bg2,
            child: AttachmentImage(att, size: null, thumb: false, fit: BoxFit.cover, placeholder: const Size(double.infinity, 160)),
          ),
        ),
      );
    }
    return Opacity(
      opacity: dim ? 0.7 : 1,
      child: Container(
        decoration: BoxDecoration(
          color: c.bg,
          borderRadius: BorderRadius.circular(LimonRadius.card),
          border: Border.all(color: marked ? c.accent : c.divider, width: marked ? 2 : 1),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
          ?img,
          Padding(
            padding: EdgeInsets.all(pad),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
              for (var i = 0; i < parts.length; i++) ...[if (i > 0) const SizedBox(height: 10), parts[i]],
            ]),
          ),
        ]),
      ),
    );
  }
}

Widget uiCard(BuildContext context, UiCtx k) =>
    Align(alignment: Alignment.centerLeft, child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 520), child: UiCard(k.c, 0, k)));

Widget uiCards(BuildContext context, UiCtx k) {
  final cards = arrOf(k.c['cards']).take(12).toList();
  final list = k.compact || jStr(k.c['layout']) == 'list';
  if (list) {
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      for (var i = 0; i < cards.length; i++) ...[if (i > 0) const SizedBox(height: 10), UiCard(cards[i], i, k)],
    ]);
  }
  return _Grid(minWidth: 220, gap: 10, children: [for (var i = 0; i < cards.length; i++) UiCard(cards[i], i, k)]);
}

/// 等宽网格（auto-fill，每列至少 [minWidth]），同一行等高
class _Grid extends StatelessWidget {
  final double minWidth;
  final double gap;
  final int? columns;

  /// 列数不超过项数（auto-fit：项少时铺满整行）
  final bool fit;
  final List<Widget> children;
  const _Grid({required this.minWidth, required this.gap, required this.children, this.columns, this.fit = false});

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, cons) {
        var n = columns ?? math.max(1, ((cons.maxWidth + gap) / (minWidth + gap)).floor());
        if (fit && columns == null) n = math.max(1, math.min(n, children.length));
        final rows = <Widget>[];
        for (var i = 0; i < children.length; i += n) {
          final row = <Widget>[];
          for (var j = 0; j < n; j++) {
            if (j > 0) row.add(SizedBox(width: gap));
            row.add(Expanded(child: i + j < children.length ? children[i + j] : const SizedBox.shrink()));
          }
          if (rows.isNotEmpty) rows.add(SizedBox(height: gap));
          rows.add(Row(crossAxisAlignment: CrossAxisAlignment.start, children: row));
        }
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: rows);
      });
}

// ---------------- stats / kv / callout ----------------

Widget uiStats(BuildContext context, UiCtx k) {
  final c = context.lc;
  final items = arrOf(k.c['items']);
  Widget stat(Json it) {
    final tr = jStr(it['trend']);
    final ic = switch (tr) { 'up' => LucideIcons.trendingUp, 'down' => LucideIcons.trendingDown, 'flat' => LucideIcons.minus, _ => null };
    final dc = tr == 'up' ? c.success : tr == 'down' ? c.danger : c.text2;
    final delta = jStr(it['delta']), hint = jStr(it['hint']);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(color: c.bg, borderRadius: BorderRadius.circular(LimonRadius.card), border: Border.all(color: c.divider)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(jStr(it['label']), style: TextStyle(fontSize: 12, color: c.text2)),
        const SizedBox(height: 4),
        Text(jStr(it['value']),
            style: TextStyle(fontSize: 14 * 1.55, fontWeight: FontWeight.w700, height: 1.25, color: c.text, fontFeatures: const [FontFeature.tabularFigures()])),
        if (delta.isNotEmpty || ic != null || hint.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Wrap(spacing: 8, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
              if (delta.isNotEmpty || ic != null)
                Row(mainAxisSize: MainAxisSize.min, children: [
                  if (ic != null) ...[Icon(ic, size: 13, color: dc), const SizedBox(width: 3)],
                  Text(delta, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: dc)),
                ]),
              if (hint.isNotEmpty) Text(hint, style: TextStyle(fontSize: 12, color: c.text2)),
            ]),
          ),
      ]),
    );
  }

  return _Grid(minWidth: 150, gap: 10, fit: true, columns: k.compact ? 2 : null, children: [for (final it in items) stat(it)]);
}

Widget uiKv(BuildContext context, UiCtx k) {
  final c = context.lc;
  final items = arrOf(k.c['items']);
  return LayoutBuilder(builder: (context, cons) {
    final kw = math.max(80.0, cons.maxWidth * 0.34);
    return Column(children: [
      for (var i = 0; i < items.length; i++)
        Container(
          padding: EdgeInsets.only(top: i == 0 ? 0 : 7, bottom: i == items.length - 1 ? 0 : 7),
          decoration: BoxDecoration(border: i == 0 ? null : Border(top: BorderSide(color: c.divider))),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            SizedBox(width: kw, child: Text(jStr(items[i]['key']), style: TextStyle(fontSize: 14, color: c.text2, height: 1.45))),
            const SizedBox(width: 12),
            Expanded(child: SelectableText(jStr(items[i]['value']), style: TextStyle(fontSize: 14, color: c.text, height: 1.45))),
          ]),
        ),
    ]);
  });
}

Color uiInfoColor(LimonColors c) => c.dark ? const Color(0xFF6E96F0) : const Color(0xFF2A62D6);

Widget uiCallout(BuildContext context, UiCtx k) {
  final c = context.lc;
  final lv = jStr(k.c['level'], 'info');
  final (IconData ic, Color col) = switch (lv) {
    'success' => (LucideIcons.circleCheck, c.success),
    'warning' => (LucideIcons.triangleAlert, c.warning),
    'error' => (LucideIcons.circleX, c.danger),
    _ => (LucideIcons.info, uiInfoColor(c)),
  };
  final title = jStr(k.c['title']), text = jStr(k.c['text']);
  return Container(
    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
    decoration: BoxDecoration(
      color: Color.alphaBlend(col.withValues(alpha: 0.07), c.bg),
      borderRadius: BorderRadius.circular(LimonRadius.card),
      border: Border.all(color: Color.lerp(c.divider, col, 0.35)!),
    ),
    child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Padding(padding: const EdgeInsets.only(top: 2), child: Icon(ic, size: 18, color: col)),
      const SizedBox(width: 10),
      Expanded(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (title.isNotEmpty) Padding(padding: const EdgeInsets.only(bottom: 2), child: Text(title, style: TextStyle(fontSize: c.body, fontWeight: FontWeight.w600, color: c.text))),
          if (text.isNotEmpty) uiMd(context, text, fontSize: c.body),
        ]),
      ),
    ]),
  );
}

// ---------------- progress ----------------

Widget uiProgress(BuildContext context, UiCtx k) {
  final c = context.lc;
  final list = arrOf(k.c['items']);
  final items = list.isNotEmpty ? list : [k.c];
  final rows = <Widget>[];
  for (var i = 0; i < items.length; i++) {
    final it = items[i];
    final mx = numOf(it['max']);
    final max = mx != null && mx > 0 ? mx : 100.0;
    final val = numOf(it['value']);
    final st = jStr(it['status']).isNotEmpty ? jStr(it['status']) : (val != null && val >= max ? 'done' : 'running');
    final pct = val == null ? null : (val / max * 100).clamp(0.0, 100.0);
    final from = k.view.lastPct[i] ?? pct ?? 0;
    if (pct != null) k.view.lastPct[i] = pct;
    final detail = jStr(it['detail']);
    final right = [if (detail.isNotEmpty) detail, if (pct != null) '${pct.round()}%'].join(' · ');
    final barColor = st == 'done' ? c.success : st == 'error' ? c.danger : (c.dark ? c.primary : c.accent);
    rows.add(Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
        if (st == 'done' || st == 'error') ...[
          Icon(st == 'done' ? LucideIcons.circleCheck : LucideIcons.circleX, size: 15, color: st == 'done' ? c.success : c.danger),
          const SizedBox(width: 6),
        ],
        Expanded(child: Text(jStr(it['label']), maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500, color: c.text))),
        const SizedBox(width: 12),
        Text(right, style: TextStyle(fontSize: 12, color: c.text2, fontFeatures: const [FontFeature.tabularFigures()])),
      ]),
      const SizedBox(height: 6),
      ClipRRect(
        borderRadius: BorderRadius.circular(3),
        child: SizedBox(
          height: 6,
          child: ColoredBox(
            color: c.dark ? const Color(0xFF2A2E33) : c.bg2,
            child: pct == null
                ? _Indeterminate(color: barColor)
                : TweenAnimationBuilder<double>(
                    tween: Tween(begin: from, end: pct),
                    duration: const Duration(milliseconds: 450),
                    curve: Curves.ease,
                    builder: (context, p, _) => FractionallySizedBox(
                      alignment: Alignment.centerLeft,
                      widthFactor: p / 100,
                      child: DecoratedBox(decoration: BoxDecoration(color: barColor, borderRadius: BorderRadius.circular(3))),
                    ),
                  ),
          ),
        ),
      ),
    ]));
  }
  return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
    for (var i = 0; i < rows.length; i++) ...[if (i > 0) const SizedBox(height: 14), rows[i]],
  ]);
}

class _Indeterminate extends StatefulWidget {
  final Color color;
  const _Indeterminate({required this.color});

  @override
  State<_Indeterminate> createState() => _IndeterminateState();
}

class _IndeterminateState extends State<_Indeterminate> with SingleTickerProviderStateMixin {
  late final AnimationController _a = AnimationController(vsync: this, duration: const Duration(milliseconds: 1300));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (TickerMode.valuesOf(context).enabled) {
      if (!_a.isAnimating) _a.repeat();
    } else {
      _a.stop();
      _a.value = 0.45;
    }
  }

  @override
  void dispose() {
    _a.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
        builder: (context, cons) => AnimatedBuilder(
          animation: _a,
          builder: (context, _) {
            final w = cons.maxWidth * 0.35;
            final x = -w + (cons.maxWidth + w) * Curves.easeInOut.transform(_a.value);
            return Stack(children: [
              Positioned(left: x, top: 0, bottom: 0, width: w, child: DecoratedBox(decoration: BoxDecoration(color: widget.color, borderRadius: BorderRadius.circular(3)))),
            ]);
          },
        ),
      );
}

// ---------------- steps ----------------

Widget uiSteps(BuildContext context, UiCtx k) {
  final c = context.lc;
  final list = arrOf(k.c['steps']);
  final vertical = jStr(k.c['direction']) == 'vertical' || (k.compact && list.length > 4);
  Widget mark(String st, int i) {
    final (Color bg, Color border, Color fg) = switch (st) {
      'done' => (c.success, c.success, Colors.white),
      'error' => (c.danger, c.danger, Colors.white),
      'active' => (c.bg, c.accent, c.text),
      _ => (c.bg, c.divider, c.text2),
    };
    final ic = switch (st) { 'done' => LucideIcons.check, 'error' => LucideIcons.x, 'skipped' => LucideIcons.minus, _ => null };
    return Container(
      width: 26,
      height: 26,
      decoration: BoxDecoration(
        color: bg,
        shape: BoxShape.circle,
        border: Border.all(color: border, width: 1.5),
        boxShadow: st == 'active' ? [BoxShadow(color: c.accent.withValues(alpha: 0.2), spreadRadius: 4)] : null,
      ),
      alignment: Alignment.center,
      child: ic != null ? Icon(ic, size: 14, color: fg) : Text('${i + 1}', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: fg)),
    );
  }

  TextStyle titleStyle(String st) => TextStyle(
        fontSize: 14,
        fontWeight: FontWeight.w500,
        height: 1.4,
        color: st == 'error' ? c.danger : (st == 'pending' || st == 'skipped' ? c.text2 : c.text),
        decoration: st == 'skipped' ? TextDecoration.lineThrough : null,
        decorationColor: c.text2,
      );

  if (vertical) {
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      for (var i = 0; i < list.length; i++)
        Stack(children: [
          if (i < list.length - 1)
            Positioned(left: 12, top: 29, bottom: 3, width: 2, child: ColoredBox(color: jStr(list[i]['status']) == 'done' ? c.success : c.divider)),
          Positioned(left: 0, top: 0, child: mark(jStr(list[i]['status'], 'pending'), i)),
          Padding(
            padding: EdgeInsets.only(left: 38, top: 3, bottom: i < list.length - 1 ? 16 : 0),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 26),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(jStr(list[i]['title']), style: titleStyle(jStr(list[i]['status'], 'pending'))),
                if (jStr(list[i]['description']).isNotEmpty)
                  Padding(padding: const EdgeInsets.only(top: 2), child: uiMd(context, jStr(list[i]['description']), fontSize: 12, color: c.text2)),
              ]),
            ),
          ),
        ]),
    ]);
  }
  return LayoutBuilder(builder: (context, cons) {
    final w = math.max(88.0, list.isEmpty ? 88.0 : cons.maxWidth / list.length);
    final row = Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      for (var i = 0; i < list.length; i++)
        SizedBox(
          width: w,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Column(children: [
              SizedBox(
                height: 26,
                child: Stack(alignment: Alignment.center, clipBehavior: Clip.none, children: [
                  if (i > 0)
                    Positioned(
                      left: -4,
                      right: w / 2 - 4 + 13 - 8,
                      top: 12,
                      height: 2,
                      child: ColoredBox(color: jStr(list[i - 1]['status']) == 'done' ? c.success : c.divider),
                    ),
                  if (i < list.length - 1)
                    Positioned(
                      right: -4,
                      left: w / 2 - 4 + 13 - 8,
                      top: 12,
                      height: 2,
                      child: ColoredBox(color: jStr(list[i]['status']) == 'done' ? c.success : c.divider),
                    ),
                  mark(jStr(list[i]['status'], 'pending'), i),
                ]),
              ),
              const SizedBox(height: 8),
              Text(jStr(list[i]['title']), textAlign: TextAlign.center, style: titleStyle(jStr(list[i]['status'], 'pending'))),
              if (jStr(list[i]['description']).isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Text(jStr(list[i]['description']), textAlign: TextAlign.center, style: TextStyle(fontSize: 12, color: c.text2, height: 1.45)),
                ),
            ]),
          ),
        ),
    ]);
    if (w * list.length <= cons.maxWidth + 0.5) return row;
    return SingleChildScrollView(scrollDirection: Axis.horizontal, child: row);
  });
}

// ---------------- checklist ----------------

void initChecklist(UiCtx k) {
  k.view.done ??= [
    for (var i = 0; i < arrOf(k.c['items']).length; i++)
      if (jBool(arrOf(k.c['items'])[i]['done'])) i,
  ];
}

String checklistBadge(UiCtx k) {
  if (k.interactive) return '';
  final items = arrOf(k.c['items']);
  return '${items.where((it) => jBool(it['done'])).length} / ${items.length}';
}

Widget uiChecklist(BuildContext context, UiCtx k) {
  final c = context.lc;
  final items = arrOf(k.c['items']);
  final ans = k.answered ? k.answer : null;
  final done = ans != null
      ? [for (final x in listOf(ans['done'])) if (x is num) x.toInt()]
      : k.interactive
          ? (k.view.done ?? <int>[])
          : [for (var i = 0; i < items.length; i++) if (jBool(items[i]['done'])) i];
  final rows = <Widget>[];
  for (var i = 0; i < items.length; i++) {
    final on = done.contains(i);
    final text = Text(jStr(items[i]['text']),
        style: TextStyle(
          fontSize: c.body,
          height: 1.45,
          color: !k.interactive && on ? c.text2 : c.text,
          decoration: !k.interactive && on ? TextDecoration.lineThrough : null,
          decorationColor: c.text2.withValues(alpha: 0.6),
        ));
    Widget row(bool hovered) => Container(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 7),
          decoration: BoxDecoration(color: hovered ? c.bg2 : null, borderRadius: BorderRadius.circular(8)),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Padding(padding: const EdgeInsets.only(top: 1), child: OptMark(on, green: !k.interactive)),
            const SizedBox(width: 10),
            Expanded(child: text),
          ]),
        );
    if (!k.interactive) {
      rows.add(row(false));
    } else {
      rows.add(Pressable(
        onTap: k.live
            ? () {
                final d = k.view.done ??= [];
                d.contains(i) ? d.remove(i) : d.add(i);
                k.refresh();
              }
            : null,
        builder: (context, hovered, pressed) => row(hovered && k.live),
      ));
    }
  }
  return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
    ...rows,
    if (k.interactive && (k.live || k.view.pending))
      UiFoot(hint: '已勾选 ${done.length} 项', children: [
        UiButton(jStr(k.c['submit_label'], '完成'),
            kind: UiBtnKind.primary,
            pending: k.view.pending,
            onTap: k.live ? () => k.submit({'done': [...(k.view.done ?? <int>[])]..sort()}) : null),
      ]),
  ]);
}

// ---------------- timeline ----------------

Widget uiTimeline(BuildContext context, UiCtx k) {
  final c = context.lc;
  final items = arrOf(k.c['items']);
  Widget dot(String st, IconData? ic) {
    final big = ic != null || st == 'done' || st == 'error';
    final (Color bg, Color border) = switch (st) {
      'done' => (c.success, c.success),
      'error' => (c.danger, c.danger),
      'active' => (c.primary, c.accent),
      _ => (c.bg, c.text2),
    };
    final fg = st == 'pending' ? c.text2 : (st == 'active' ? c.onPrimary : Colors.white);
    final mark = ic ?? (st == 'done' ? LucideIcons.check : st == 'error' ? LucideIcons.x : null);
    return Container(
      width: big ? 22 : 12,
      height: big ? 22 : 12,
      margin: EdgeInsets.only(top: big ? 0 : 5),
      decoration: BoxDecoration(
        color: bg,
        shape: BoxShape.circle,
        border: Border.all(color: border, width: 2),
        boxShadow: st == 'active' ? [BoxShadow(color: c.accent.withValues(alpha: 0.2), spreadRadius: 4)] : null,
      ),
      child: mark != null ? Icon(mark, size: ic != null ? 12 : 11, color: fg) : null,
    );
  }

  return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
    for (var i = 0; i < items.length; i++)
      Stack(children: [
        if (i < items.length - 1)
          Positioned(
            left: 10,
            top: (uiIcon(items[i]['icon']) != null || ['done', 'error'].contains(jStr(items[i]['status']))) ? 26 : 21,
            bottom: 4,
            width: 2,
            child: ColoredBox(color: c.divider),
          ),
        Positioned(
          top: 0,
          left: 0,
          width: 22,
          child: Center(child: dot(jStr(items[i]['status'], 'pending'), uiIcon(items[i]['icon']))),
        ),
        Padding(
          padding: EdgeInsets.only(left: 34, bottom: i < items.length - 1 ? 16 : 0),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            if (jStr(items[i]['time']).isNotEmpty)
              Text(fmtDTShort(jStr(items[i]['time'])), style: TextStyle(fontSize: 12, height: 1.6, color: c.text2, fontFeatures: const [FontFeature.tabularFigures()])),
            Text(jStr(items[i]['title']),
                style: TextStyle(fontSize: c.body, height: 1.45, fontWeight: FontWeight.w500, color: jStr(items[i]['status'], 'pending') == 'pending' ? c.text2 : c.text)),
            if (jStr(items[i]['description']).isNotEmpty)
              Padding(padding: const EdgeInsets.only(top: 2), child: uiMd(context, jStr(items[i]['description']), fontSize: 13, color: c.text2)),
          ]),
        ),
      ]),
  ]);
}

// ---------------- form ----------------

Widget uiForm(BuildContext context, UiCtx k) => UiFormView(k);
