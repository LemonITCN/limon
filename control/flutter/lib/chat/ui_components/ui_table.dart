/// 数据表：排序、过滤、分页、单选 / 多选行。排序、过滤、翻页在作答后仍可用。
library;

import 'dart:math' as math;

import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';

import '../../models/models.dart';
import '../../ui/widgets.dart';
import '../message_text.dart' show openExternalLink;
import 'ui_common.dart';
import 'ui_dates.dart';

List<Json> _cols(Json c) => arrOf(c['columns']).take(20).toList();
List<Json> _rows(Json c) => arrOf(c['rows']).take(500).toList();

double _pct(double n) => n.abs() <= 1 && n != n.roundToDouble() ? n * 100 : n;

String cellText(Object? v, Json col) {
  if (v == null) return '';
  switch (jStr(col['kind'])) {
    case 'number':
      final n = numOf(v);
      return n == null ? '$v' : fmtNum(n);
    case 'percent':
      final n = numOf(v);
      return n == null ? '$v' : '${fmtNum(_pct(n), digits: 1)}%';
    case 'date':
    case 'datetime':
      return v is String ? fmtDTFull(v) : '$v';
    case 'link':
      return v is Map ? jStr(v['label'], jStr(v['url'])) : '$v';
    case 'tag':
      return v is Map ? jStr(v['label']) : '$v';
    default:
      return v is Map || v is List ? '$v' : '$v';
  }
}

Object? _sortValue(Object? v, Json col) {
  if (v == null || v == '') return null;
  switch (jStr(col['kind'])) {
    case 'number':
    case 'percent':
      return numOf(v);
    case 'date':
    case 'datetime':
      final p = parseDT(v);
      return p == null ? '$v' : (p.day * 1440 + (p.min ?? 0)).toDouble();
    default:
      return cellText(v, col);
  }
}

int _cmpText(String a, String b) {
  // 数字按数值比较，其余按字符
  final na = num.tryParse(a), nb = num.tryParse(b);
  if (na != null && nb != null) return na.compareTo(nb);
  return a.toLowerCase().compareTo(b.toLowerCase());
}

List<int> _visible(Json c, UiView v) {
  final cs = _cols(c), rs = _rows(c);
  var idx = List<int>.generate(rs.length, (i) => i);
  final q = v.filter.text.trim().toLowerCase();
  if (q.isNotEmpty) idx = idx.where((i) => cs.any((col) => cellText(rs[i][jStr(col['key'])], col).toLowerCase().contains(q))).toList();
  final col = cs.where((x) => jStr(x['key']) == v.sortKey).firstOrNull;
  if (col != null && v.sortDir != 0) {
    final key = jStr(col['key']);
    idx.sort((a, b) {
      final va = _sortValue(rs[a][key], col), vb = _sortValue(rs[b][key], col);
      if (va == null && vb == null) return a - b;
      if (va == null) return 1;
      if (vb == null) return -1;
      var r = va is double && vb is double ? va.compareTo(vb) : _cmpText('$va', '$vb');
      if (r == 0) return a - b;
      return r * v.sortDir;
    });
  }
  return idx;
}

int _pageSize(Json c) {
  final n = numOf(c['page_size']);
  return n != null && n > 0 ? n.round().clamp(3, 200) : 20;
}

class UiTable extends StatelessWidget {
  final UiCtx k;
  const UiTable(this.k, {super.key});

  String get _mode {
    final m = jStr(k.c['select'], 'none');
    return k.interactive && (m == 'single' || m == 'multiple') ? m : 'none';
  }

  List<int> get _sel => k.answered ? [for (final x in listOf(k.answer['rows'])) if (x is num) x.toInt()] : k.view.rows;

  @override
  Widget build(BuildContext context) {
    final lc = context.lc;
    final c = k.c;
    final v = k.view;
    final cs = _cols(c), rs = _rows(c);
    final mode = _mode;
    final sel = _sel;
    final vis = _visible(c, v);
    final ps = _pageSize(c);
    final pages = math.max(1, (vis.length / ps).ceil());
    if (v.page >= pages) v.page = pages - 1;
    final shown = vis.skip(v.page * ps).take(ps).toList();
    final sortable = c['sortable'] != false;
    final canPick = mode != 'none' && k.live;
    final filterable = c['filterable'] is bool ? c['filterable'] as bool : rs.length > ps;

    String align(Json col) => jStr(col['align']).isNotEmpty ? jStr(col['align']) : (['number', 'percent'].contains(jStr(col['kind'])) ? 'right' : 'left');
    TextAlign ta(String a) => a == 'right' ? TextAlign.right : a == 'center' ? TextAlign.center : TextAlign.left;
    Alignment al(String a) => a == 'right' ? Alignment.centerRight : a == 'center' ? Alignment.center : Alignment.centerLeft;

    void pick(int i) {
      if (!k.live) return;
      if (mode == 'single') {
        v.rows = v.rows.isNotEmpty && v.rows.first == i ? [] : [i];
      } else {
        v.rows.contains(i) ? v.rows.remove(i) : v.rows.add(i);
      }
      v.error = '';
      k.refresh();
    }

    Widget cell(Object? val, Json col) {
      final a = align(col);
      if (val == null || val == '') return Text('—', textAlign: ta(a), style: TextStyle(fontSize: 14, color: lc.text2));
      final kind = jStr(col['kind']);
      if (kind == 'link') {
        final url = val is Map ? jStr(val['url']) : '$val';
        final label = val is Map ? jStr(val['label'], url) : '$val';
        if (!isHttpUrl(url)) return Text(label, textAlign: ta(a), style: TextStyle(fontSize: 14, color: lc.text));
        return Pressable(
          onTap: () => openExternalLink(url),
          builder: (context, hovered, pressed) =>
              Text(label, textAlign: ta(a), style: TextStyle(fontSize: 14, color: lc.accent, decoration: hovered ? TextDecoration.underline : null, decorationColor: lc.accent)),
        );
      }
      if (kind == 'tag') {
        final label = val is Map ? jStr(val['label']) : '$val';
        final col0 = uiColor(val is Map ? val['color'] : null, 'gray');
        return Align(
          alignment: al(a),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            decoration: BoxDecoration(color: uiTint(lc, col0, lc.dark ? 0.22 : 0.13), borderRadius: BorderRadius.circular(999)),
            child: Text(label, style: TextStyle(fontSize: 12, height: 1.5, fontWeight: FontWeight.w500, color: uiFg(lc, col0))),
          ),
        );
      }
      final numeric = kind == 'number' || kind == 'percent';
      return Text(cellText(val, col),
          textAlign: ta(a),
          softWrap: !k.compact,
          style: TextStyle(fontSize: 14, color: lc.text, height: 1.4, fontFeatures: numeric ? const [FontFeature.tabularFigures()] : null));
    }

    // 表头
    final headCells = <Widget>[];
    if (mode == 'multiple') {
      final all = vis.isNotEmpty && vis.every(sel.contains);
      final some = !all && vis.any(sel.contains);
      headCells.add(canPick
          ? Pressable(
              semanticLabel: '全选',
              onTap: () {
                v.rows = all ? v.rows.where((i) => !vis.contains(i)).toList() : {...v.rows, ...vis}.toList();
                k.refresh();
              },
              builder: (context, hovered, pressed) => OptMark(all, some: some),
            )
          : const SizedBox.shrink());
    } else if (mode == 'single') {
      headCells.add(const SizedBox.shrink());
    }
    for (final col in cs) {
      final key = jStr(col['key']);
      final label = jStr(col['label'], key);
      final a = align(col);
      final style = TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: lc.text2);
      if (!sortable) {
        headCells.add(Text(label, textAlign: ta(a), style: style));
        continue;
      }
      final on = v.sortKey == key && v.sortDir != 0;
      final ic = on ? (v.sortDir == 1 ? LucideIcons.arrowUp : LucideIcons.arrowDown) : LucideIcons.chevronsUpDown;
      headCells.add(Align(
        alignment: al(a),
        child: Pressable(
          onTap: () {
            if (v.sortKey != key) {
              v.sortKey = key;
              v.sortDir = 1;
            } else {
              v.sortDir = v.sortDir == 1 ? -1 : v.sortDir == -1 ? 0 : 1;
            }
            v.page = 0;
            k.refresh();
          },
          builder: (context, hovered, pressed) {
            final color = on || hovered ? lc.text : lc.text2;
            final children = [
              Flexible(child: Text(label, style: style.copyWith(color: color))),
              const SizedBox(width: 4),
              Opacity(opacity: on ? 1 : 0.45, child: Icon(ic, size: 12, color: color)),
            ];
            return Row(mainAxisSize: MainAxisSize.min, children: a == 'right' ? children.reversed.toList() : children);
          },
        ),
      ));
    }

    final selCol = mode != 'none';
    final widths = <int, TableColumnWidth>{
      if (selCol) 0: const FixedColumnWidth(34),
      for (var j = 0; j < cs.length; j++) j + (selCol ? 1 : 0): k.compact ? const IntrinsicColumnWidth() : const FlexColumnWidth(),
    };
    final rowsW = <TableRow>[
      TableRow(
        decoration: BoxDecoration(color: lc.bg2, borderRadius: const BorderRadius.vertical(top: Radius.circular(8))),
        children: [for (final h in headCells) _pad(h, header: true, sel: selCol && identical(h, headCells.first))],
      ),
    ];
    for (final i in shown) {
      final on = sel.contains(i);
      final r = rs[i];
      final cells = <Widget>[
        if (mode == 'multiple') OptMark(on),
        if (mode == 'single') OptMark(on, radio: true),
        for (final col in cs) cell(r[jStr(col['key'])], col),
      ];
      rowsW.add(TableRow(
        decoration: BoxDecoration(
          color: on ? uiTint(lc, lc.primary, 0.13) : null,
          border: Border(bottom: BorderSide(color: lc.divider)),
        ),
        children: [
          for (var j = 0; j < cells.length; j++)
            canPick
                ? GestureDetector(behavior: HitTestBehavior.opaque, onTap: () => pick(i), child: MouseRegion(cursor: SystemMouseCursors.click, child: _pad(cells[j], sel: selCol && j == 0)))
                : _pad(cells[j], sel: selCol && j == 0),
        ],
      ));
    }
    Widget table = Table(
      columnWidths: widths,
      defaultVerticalAlignment: TableCellVerticalAlignment.middle,
      border: TableBorder(horizontalInside: BorderSide.none, bottom: BorderSide.none),
      children: rowsW,
    );
    if (shown.isEmpty) {
      table = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        table,
        Container(
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(border: Border(bottom: BorderSide(color: lc.divider))),
          child: Text(v.filter.text.isNotEmpty ? '没有匹配的行' : '没有数据', textAlign: TextAlign.center, style: TextStyle(fontSize: 14, color: lc.text2)),
        ),
      ]);
    }
    if (k.compact) {
      table = SingleChildScrollView(scrollDirection: Axis.horizontal, child: table);
    }
    final count = v.filter.text.isNotEmpty ? '${vis.length} / ${rs.length} 行' : '${rs.length} 行';
    final hint = '$count${mode != 'none' && sel.isNotEmpty ? ' · 已选 ${sel.length} 行' : ''}';
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (filterable)
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Align(
            alignment: Alignment.centerLeft,
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: k.compact ? double.infinity : 280),
              child: UiInput(
                controller: v.filter,
                placeholder: '搜索',
                prefix: Icon(LucideIcons.search, size: 15, color: lc.text2),
                onChanged: (_) {
                  v.page = 0;
                  k.refresh();
                },
              ),
            ),
          ),
        ),
      table,
      Padding(
        padding: const EdgeInsets.only(top: 10),
        child: Row(children: [
          Expanded(child: UiHint(hint)),
          if (pages > 1) ...[
            LIconButton(LucideIcons.chevronLeft, tooltip: '上一页', size: 16, box: 28, onPressed: v.page > 0 ? () => _turn(-1) : null),
            SizedBox(
              width: 44,
              child: Text('${v.page + 1} / $pages', textAlign: TextAlign.center, style: TextStyle(fontSize: 12, color: lc.text2, fontFeatures: const [FontFeature.tabularFigures()])),
            ),
            LIconButton(LucideIcons.chevronRight, tooltip: '下一页', size: 16, box: 28, onPressed: v.page < pages - 1 ? () => _turn(1) : null),
          ],
          if (mode != 'none' && (k.live || v.pending)) ...[
            const SizedBox(width: 10),
            UiButton(jStr(c['submit_label'], '确定'),
                kind: UiBtnKind.primary,
                pending: v.pending,
                onTap: k.live
                    ? () {
                        if (v.rows.isEmpty) {
                          v.error = '请至少选一行';
                          k.refresh();
                          return;
                        }
                        k.submit({'rows': [...v.rows]..sort()});
                      }
                    : null),
          ],
        ]),
      ),
    ]);
  }

  void _turn(int d) {
    k.view.page = math.max(0, k.view.page + d);
    k.refresh();
  }

  Widget _pad(Widget child, {bool header = false, bool sel = false}) => Padding(
        padding: EdgeInsets.only(left: 10, right: sel ? 0 : 10, top: 8, bottom: 8),
        child: child,
      );
}

Widget uiTable(BuildContext context, UiCtx k) => UiTable(k);
