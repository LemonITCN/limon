/// 表单组件：文本、多行、数字、下拉、多选标签、日期、时间、日期时间、滑块、开关；提交前逐项校验。
library;

import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';

import '../../models/models.dart';
import '../../ui/widgets.dart';
import '../message_text.dart';
import 'ui_common.dart';
import 'ui_dates.dart';

String _kind(Json f) => jStr(f['kind'], 'text');

Object? _empty(Json f) => switch (_kind(f)) {
      'switch' => false,
      'multiselect' => <String>[],
      'slider' => numOf(f['min']) ?? 0,
      _ => '',
    };

bool _isEmpty(Object? v) => v == null || v == '' || (v is List && v.isEmpty);

final _dateRe = RegExp(r'^\d{4}-\d{1,2}-\d{1,2}$');
final _timeRe = RegExp(r'^\d{1,2}:\d{2}$');
final _dtRe = RegExp(r'^\d{4}-\d{1,2}-\d{1,2}T\d{1,2}:\d{2}$');

String _fieldError(Json f, Object? raw) {
  final k = _kind(f);
  if (_isEmpty(raw)) return jBool(f['required']) && k != 'switch' ? '必填' : '';
  if (k == 'number' || k == 'slider') {
    final n = numOf(raw);
    if (n == null) return '请输入数字';
    final min = numOf(f['min']), max = numOf(f['max']);
    if (min != null && n < min) return '不能小于 ${fmtNum(min)}';
    if (max != null && n > max) return '不能大于 ${fmtNum(max)}';
  }
  if (k == 'select' && !arrOf(f['options']).any((o) => jStr(o['value']) == raw)) return '请选择';
  if (k == 'date' && raw is String && !_dateRe.hasMatch(raw.trim())) return '请按 2026-01-31 的格式填写';
  if (k == 'time' && raw is String && !_timeRe.hasMatch(raw.trim())) return '请按 09:30 的格式填写';
  if (k == 'datetime' && raw is String && !_dtRe.hasMatch(raw.trim())) return '请填写日期和时间';
  return '';
}

class UiFormView extends StatefulWidget {
  final UiCtx k;
  const UiFormView(this.k, {super.key});

  @override
  State<UiFormView> createState() => _UiFormViewState();
}

class _UiFormViewState extends State<UiFormView> {
  UiCtx get k => widget.k;
  List<Json> get fields => arrOf(k.c['fields']);

  void _init() {
    final v = k.view;
    if (v.inited) return;
    v.inited = true;
    for (final f in fields) {
      final name = jStr(f['name']);
      if (v.values.containsKey(name)) continue;
      final d = f['default'];
      v.values[name] = d == null ? _empty(f) : (d is List ? [...d.map((e) => '$e')] : d);
    }
  }

  void _set(Json f, Object? value) {
    final name = jStr(f['name']);
    k.view.values[name] = value;
    if (k.view.tried) k.view.errors = {...k.view.errors, name: _fieldError(f, value)};
    k.refresh();
  }

  void _submit() {
    final v = k.view;
    final errors = <String, String>{};
    final out = <String, dynamic>{};
    for (final f in fields) {
      final name = jStr(f['name']);
      final raw = v.values[name];
      final e = _fieldError(f, raw);
      if (e.isNotEmpty) {
        errors[name] = e;
        continue;
      }
      final kind = _kind(f);
      if (kind == 'switch') {
        out[name] = raw == true;
      } else if (kind == 'multiselect') {
        final list = raw is List ? raw : const [];
        out[name] = [for (final o in arrOf(f['options'])) if (list.contains(jStr(o['value']))) jStr(o['value'])];
      } else if (_isEmpty(raw)) {
        continue;
      } else if (kind == 'number' || kind == 'slider') {
        out[name] = numOf(raw);
      } else {
        out[name] = '$raw'.trim();
      }
    }
    v.errors = errors;
    v.tried = true;
    if (errors.isNotEmpty) {
      v.error = '';
      k.refresh();
      return;
    }
    k.submit({'values': out});
  }

  @override
  Widget build(BuildContext context) {
    _init();
    final c = context.lc;
    final ans = k.answered ? jMap(k.answer['values']) : null;
    final vals = ans ?? k.view.values;
    final rows = <Widget>[];
    for (final f in fields) {
      final name = jStr(f['name']);
      if (ans != null && !ans.containsKey(name)) continue;
      final kind = _kind(f);
      final err = ans == null && k.view.tried ? (k.view.errors[name] ?? '') : '';
      final label = Text.rich(TextSpan(children: [
        TextSpan(text: jStr(f['label'], name)),
        if (jBool(f['required'])) TextSpan(text: ' *', style: TextStyle(color: c.danger)),
      ]), style: TextStyle(fontSize: 13, fontWeight: FontWeight.w500, color: c.text));
      final ctl = _control(context, f, kind, vals[name], ans != null, err.isNotEmpty);
      rows.add(Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (kind == 'switch')
          Row(children: [Expanded(child: label), ctl])
        else ...[
          label,
          const SizedBox(height: 6),
          ctl,
        ],
        if (jStr(f['description']).isNotEmpty) Padding(padding: const EdgeInsets.only(top: 4), child: Text(jStr(f['description']), style: TextStyle(fontSize: 12, color: c.text2))),
        if (err.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 4), child: Text(err, style: TextStyle(fontSize: 12, color: c.danger))),
      ]));
    }
    final desc = jStr(k.c['description']);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (desc.isNotEmpty) Padding(padding: const EdgeInsets.only(bottom: 12), child: ChatMarkdown(desc, fontSize: 14, lineHeight: 1.55)),
      for (var i = 0; i < rows.length; i++) ...[if (i > 0) const SizedBox(height: 14), rows[i]],
      if (k.live || k.view.pending)
        UiFoot(children: [UiButton(jStr(k.c['submit_label'], '提交'), kind: UiBtnKind.primary, pending: k.view.pending, onTap: k.live ? _submit : null)]),
    ]);
  }

  Widget _text(Json f, String name, Object? v, bool answered, bool invalid, {int lines = 1, TextInputType? type, Widget? suffix, String? placeholder}) {
    final ctl = k.view.input(name, v == null ? '' : (v is num ? fmtNumPlain(v) : '$v'));
    if (answered) ctl.text = v == null ? '' : (v is num ? fmtNumPlain(v) : '$v');
    return UiInput(
      controller: ctl,
      enabled: k.live,
      invalid: invalid,
      placeholder: placeholder ?? (jStr(f['placeholder']).isEmpty ? null : jStr(f['placeholder'])),
      maxLines: lines,
      minLines: lines,
      keyboardType: type,
      suffix: suffix,
      onChanged: (s) => _set(f, s),
      onSubmitted: lines == 1 ? (_) => _submit() : null,
    );
  }

  Widget _control(BuildContext context, Json f, String kind, Object? v, bool answered, bool invalid) {
    final c = context.lc;
    final name = jStr(f['name']);
    final opts = arrOf(f['options']);
    switch (kind) {
      case 'textarea':
        return _text(f, name, v, answered, invalid, lines: 3);
      case 'number':
        return _text(f, name, v, answered, invalid, type: const TextInputType.numberWithOptions(decimal: true, signed: true));
      case 'select':
        final cur = opts.where((o) => jStr(o['value']) == v).firstOrNull;
        return Builder(
          builder: (bc) => _Picker(
            text: cur == null ? jStr(f['placeholder'], '请选择') : jStr(cur['label']),
            muted: cur == null,
            icon: LucideIcons.chevronDown,
            enabled: k.live,
            invalid: invalid,
            onTap: () async {
              final r = await showMenuBelow<String>(bc, [for (final o in opts) LMenuItem(jStr(o['value']), jStr(o['label']), icon: jStr(o['value']) == v ? LucideIcons.check : null)]);
              if (r != null) _set(f, r);
            },
          ),
        );
      case 'multiselect':
        final list = v is List ? v.map((e) => '$e').toList() : <String>[];
        return Wrap(spacing: 6, runSpacing: 6, children: [
          for (final o in opts)
            _ChipOpt(
              label: jStr(o['label']),
              on: list.contains(jStr(o['value'])),
              enabled: k.live,
              onTap: () {
                final val = jStr(o['value']);
                final next = [...list];
                next.contains(val) ? next.remove(val) : next.add(val);
                _set(f, next);
              },
            ),
        ]);
      case 'date':
        return Builder(
          builder: (bc) => _text(f, name, v, answered, invalid,
              placeholder: '2026-01-31',
              suffix: _SuffixBtn(
                icon: LucideIcons.calendar,
                enabled: k.live,
                onTap: () async {
                  final d = await pickDate(bc, parseDT(v)?.day);
                  if (d == null) return;
                  k.view.input(name, '').text = fmtDate(d);
                  _set(f, fmtDate(d));
                },
              )),
        );
      case 'time':
        return Builder(
          builder: (bc) => _text(f, name, v, answered, invalid,
              placeholder: '09:30',
              suffix: _SuffixBtn(
                icon: LucideIcons.clock,
                enabled: k.live,
                onTap: () async {
                  final t = await pickTime(bc, v is String ? parseHM(v, -1) : -1);
                  if (t == null) return;
                  k.view.input(name, '').text = fmtHM(t);
                  _set(f, fmtHM(t));
                },
              )),
        );
      case 'datetime':
        final s = v is String ? v : '';
        final p = parseDT(s);
        final dPart = s.contains('T') ? s.split('T').first : s;
        final tPart = s.contains('T') ? s.split('T').last : '';
        void setParts(String d, String t) => _set(f, d.isEmpty && t.isEmpty ? '' : '${d.trim()}T${t.trim()}');
        return Row(children: [
          Expanded(
            flex: 3,
            child: Builder(
              builder: (bc) => _Picker(
                text: dPart.isEmpty ? '日期' : dPart,
                muted: dPart.isEmpty,
                icon: LucideIcons.calendar,
                enabled: k.live,
                invalid: invalid,
                onTap: () async {
                  final d = await pickDate(bc, p?.day);
                  if (d != null) setParts(fmtDate(d), tPart.isEmpty ? '09:00' : tPart);
                },
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            flex: 2,
            child: Builder(
              builder: (bc) => _Picker(
                text: tPart.isEmpty ? '时间' : tPart,
                muted: tPart.isEmpty,
                icon: LucideIcons.clock,
                enabled: k.live,
                invalid: invalid,
                onTap: () async {
                  final t = await pickTime(bc, p?.min ?? -1);
                  if (t != null) setParts(dPart.isEmpty ? fmtDate(today()) : dPart, fmtHM(t));
                },
              ),
            ),
          ),
        ]);
      case 'slider':
        final min = numOf(f['min']) ?? 0, max = numOf(f['max']) ?? 100;
        final step = numOf(f['step']) ?? 1;
        final val = (numOf(v) ?? min).clamp(min, max).toDouble();
        final div = step > 0 && max > min ? ((max - min) / step).round() : null;
        return Row(children: [
          Expanded(
            child: SliderTheme(
              data: SliderThemeData(
                activeTrackColor: c.dark ? c.primary : c.accent,
                inactiveTrackColor: c.bg2,
                thumbColor: c.dark ? c.primary : c.accent,
                overlayColor: c.accent.withValues(alpha: 0.12),
                trackHeight: 4,
                showValueIndicator: ShowValueIndicator.never,
                tickMarkShape: SliderTickMarkShape.noTickMark,
              ),
              child: Slider(
                value: val,
                min: min.toDouble(),
                max: max.toDouble(),
                divisions: div != null && div > 0 && div <= 1000 ? div : null,
                onChanged: k.live ? (x) => _set(f, x) : null,
              ),
            ),
          ),
          SizedBox(
            width: 56,
            child: Text(fmtNum(val), textAlign: TextAlign.right, style: TextStyle(fontSize: 13, color: c.text, fontFeatures: const [FontFeature.tabularFigures()])),
          ),
        ]);
      case 'switch':
        return LSwitch(value: v == true, onChanged: k.live ? (x) => _set(f, x) : null);
      default:
        return _text(f, name, v, answered, invalid);
    }
  }
}

/// 数字原样显示（不加千分位），放进输入框
String fmtNumPlain(num v) => v == v.roundToDouble() ? v.toInt().toString() : v.toString();

class _SuffixBtn extends StatelessWidget {
  final IconData icon;
  final bool enabled;
  final VoidCallback onTap;
  const _SuffixBtn({required this.icon, required this.enabled, required this.onTap});

  @override
  Widget build(BuildContext context) => LIconButton(icon, size: 16, box: 32, color: context.lc.text2, onPressed: enabled ? onTap : null);
}

/// 点开选择的输入框外观（下拉、日期、时间）
class _Picker extends StatelessWidget {
  final String text;
  final bool muted;
  final IconData icon;
  final bool enabled;
  final bool invalid;
  final VoidCallback onTap;
  const _Picker({required this.text, required this.muted, required this.icon, required this.enabled, required this.invalid, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    return Pressable(
      onTap: enabled ? onTap : null,
      builder: (context, hovered, pressed) => Container(
        height: 36,
        padding: const EdgeInsets.only(left: 10, right: 10),
        decoration: BoxDecoration(
          color: enabled ? c.bg : c.bg2,
          borderRadius: BorderRadius.circular(LimonRadius.control),
          border: Border.all(color: invalid ? c.danger : (hovered && enabled ? c.accent : c.divider), width: invalid ? 1.5 : 1),
        ),
        child: Row(children: [
          Expanded(child: Text(text, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 14, color: muted ? c.text2.withValues(alpha: 0.8) : c.text))),
          Icon(icon, size: 15, color: c.text2),
        ]),
      ),
    );
  }
}

class _ChipOpt extends StatelessWidget {
  final String label;
  final bool on;
  final bool enabled;
  final VoidCallback onTap;
  const _ChipOpt({required this.label, required this.on, required this.enabled, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    return Opacity(
      opacity: !enabled && !on ? 0.55 : 1,
      child: Pressable(
        onTap: enabled ? onTap : null,
        builder: (context, hovered, pressed) => Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
          decoration: BoxDecoration(
            color: on ? uiTint(c, c.primary, 0.16) : (hovered && enabled ? c.bg2 : c.bg),
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: on ? c.accent : c.divider),
          ),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            if (on) ...[Icon(LucideIcons.check, size: 13, color: c.text), const SizedBox(width: 4)],
            Text(label, style: TextStyle(fontSize: 13, color: c.text)),
          ]),
        ),
      ),
    );
  }
}

// ---------------- 日期、时间选择 ----------------

/// 小月历：选一天，返回天数
Future<int?> pickDate(BuildContext context, int? initial) => showAnchored<int>(
      context,
      width: 280,
      maxHeight: 340,
      builder: (ctx) => _MonthPicker(initial: initial),
    );

/// 时间列表（每 30 分钟一项）：返回分钟数
Future<int?> pickTime(BuildContext context, int initial) => showAnchored<int>(
      context,
      width: 160,
      maxHeight: 300,
      builder: (ctx) {
        final c = ctx.lc;
        final list = [for (var m = 0; m < 1440; m += 30) m];
        final start = initial >= 0 ? list.indexWhere((m) => m >= initial) : 18;
        return ListView.builder(
          controller: ScrollController(initialScrollOffset: (start < 0 ? 0 : start) * 34.0),
          itemExtent: 34,
          padding: const EdgeInsets.symmetric(vertical: 4),
          itemCount: list.length,
          itemBuilder: (ctx, i) => Pressable(
            onTap: () => Navigator.of(ctx).pop(list[i]),
            builder: (ctx, hovered, pressed) => Container(
              color: hovered ? c.hover : null,
              padding: const EdgeInsets.symmetric(horizontal: 14),
              alignment: Alignment.centerLeft,
              child: Text(fmtHM(list[i]),
                  style: TextStyle(fontSize: 14, color: c.text, fontWeight: list[i] == initial ? FontWeight.w600 : FontWeight.w400, fontFeatures: const [FontFeature.tabularFigures()])),
            ),
          ),
        );
      },
    );

class _MonthPicker extends StatefulWidget {
  final int? initial;
  const _MonthPicker({this.initial});

  @override
  State<_MonthPicker> createState() => _MonthPickerState();
}

class _MonthPickerState extends State<_MonthPicker> {
  late int _cursor = monthStart(widget.initial ?? today());

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    final t = ymd(_cursor);
    final first = weekStart(_cursor);
    final td = today();
    return Padding(
      padding: const EdgeInsets.all(10),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Row(children: [
          Expanded(child: Text('${t.y}年${t.m}月', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: c.text))),
          LIconButton(LucideIcons.chevronLeft, tooltip: '上个月', size: 16, box: 28, onPressed: () => setState(() => _cursor = addMonths(_cursor, -1))),
          LIconButton(LucideIcons.chevronRight, tooltip: '下个月', size: 16, box: 28, onPressed: () => setState(() => _cursor = addMonths(_cursor, 1))),
        ]),
        const SizedBox(height: 6),
        Row(children: [
          for (final w in const ['一', '二', '三', '四', '五', '六', '日']) Expanded(child: Center(child: Text(w, style: TextStyle(fontSize: 12, color: c.text2)))),
        ]),
        const SizedBox(height: 4),
        for (var r = 0; r < 6; r++)
          Row(children: [
            for (var d = 0; d < 7; d++)
              Expanded(
                child: Builder(builder: (ctx) {
                  final n = first + r * 7 + d;
                  final inMonth = ymd(n).m == t.m;
                  final sel = n == widget.initial;
                  return Pressable(
                    onTap: () => Navigator.of(context).pop(n),
                    builder: (ctx, hovered, pressed) => Container(
                      height: 32,
                      margin: const EdgeInsets.all(1),
                      decoration: BoxDecoration(
                        color: sel ? c.primary : (hovered ? c.hover : null),
                        shape: BoxShape.circle,
                        border: n == td && !sel ? Border.all(color: c.accent) : null,
                      ),
                      alignment: Alignment.center,
                      child: Text('${ymd(n).d}',
                          style: TextStyle(fontSize: 13, color: sel ? c.onPrimary : (inMonth ? c.text : c.text2.withValues(alpha: 0.55)), fontFeatures: const [FontFeature.tabularFigures()])),
                    ),
                  );
                }),
              ),
          ]),
      ]),
    );
  }
}
