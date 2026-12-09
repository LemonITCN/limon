/// 第 3 阶段各页面共用的小部件：栏目内的导航栈、子页面框架、编辑页框架（手机全屏 / 宽屏对话框）、
/// 表单字段、下拉选择、日期时间选择、小标签、键值对编辑、保存与选择文件、系统图标、智能体图标与颜色。
library;

import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';

import '../chat/message_widgets.dart' show Mascot;
import '../core/client.dart';
import '../models/models.dart';
import '../state/app_state.dart';
import '../state/scope.dart';
import '../ui/adaptive_shell.dart';
import '../ui/widgets.dart';

// ---------------- 栏目内的导航栈 ----------------

/// 每个栏目（Worker、定时任务、通知、设置）自己的导航栈：手机上标签栏不被盖住，宽屏上子页面在主区里打开。
class SubNavigator extends StatefulWidget {
  final WidgetBuilder root;
  const SubNavigator({super.key, required this.root});

  @override
  State<SubNavigator> createState() => _SubNavigatorState();
}

class _SubNavigatorState extends State<SubNavigator> {
  final _key = GlobalKey<NavigatorState>();

  @override
  Widget build(BuildContext context) {
    return NavigatorPopHandler(
      onPopWithResult: (_) => _key.currentState?.maybePop(),
      child: Navigator(
        key: _key,
        onGenerateRoute: (s) => _route(widget.root, s),
      ),
    );
  }
}

Route<T> _route<T>(WidgetBuilder b, [RouteSettings? s]) =>
    MaterialPageRoute<T>(settings: s, builder: (ctx) => Material(color: ctx.lc.bg, child: b(ctx)));

/// 在当前栏目里打开子页面
Future<T?> pushSub<T>(BuildContext context, WidgetBuilder builder) => Navigator.of(context).push<T>(_route<T>(builder));

/// 顶栏左侧：栏目里能返回时是返回，否则交给外壳（手机无按钮，宽屏侧边栏收起时是展开按钮）
List<Widget> subLeading(BuildContext context) {
  final nav = Navigator.maybeOf(context);
  if (nav != null && nav.canPop()) {
    return [LIconButton(LIcons.chevronLeft, tooltip: '返回', size: 22, onPressed: () => nav.maybePop())];
  }
  return ShellScope.of(context).leading(context);
}

/// 子页面：顶栏 + 居中限宽的滚动内容
class SubPage extends StatelessWidget {
  final String title;
  final List<Widget> actions;
  final List<Widget> children;
  final double maxWidth;
  final Future<void> Function()? onRefresh;

  /// 不滚动的内容（自己处理滚动，如列表、文件浏览器）
  final Widget? body;

  const SubPage({super.key, required this.title, this.actions = const [], this.children = const [], this.maxWidth = 680, this.onRefresh, this.body});

  @override
  Widget build(BuildContext context) {
    final shell = ShellScope.of(context);
    final nav = Navigator.maybeOf(context);
    final root = nav == null || !nav.canPop();
    Widget content = body ??
        ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
          children: [
            Center(
              child: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: maxWidth),
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: spaced(children)),
              ),
            ),
          ],
        );
    if (onRefresh != null && body == null) {
      content = RefreshIndicator(onRefresh: onRefresh!, color: context.lc.accent, child: content);
    }
    return Column(children: [
      LTopBar(titleText: title, leftInset: shell.mainLeftInset, leading: subLeading(context), actions: actions, centerTitle: shell.phone && !root),
      Expanded(child: content),
    ]);
  }
}

// ---------------- 编辑页 ----------------

/// 打开编辑页：手机整屏（盖住标签栏），宽屏为窗口中间的对话框。编辑页用 [EditorFrame]，`Navigator.pop(context, 结果)` 关闭。
Future<T?> openEditor<T>(BuildContext context, WidgetBuilder builder, {double width = 640, bool dismissible = true}) {
  final size = MediaQuery.sizeOf(context);
  if (size.width < 600) {
    return Navigator.of(context, rootNavigator: true).push<T>(MaterialPageRoute<T>(
      fullscreenDialog: true,
      builder: (ctx) => Material(color: ctx.lc.bg, child: SafeArea(top: false, child: builder(ctx))),
    ));
  }
  return showDialog<T>(
    context: context,
    useRootNavigator: true,
    barrierDismissible: dismissible,
    builder: (ctx) {
      final c = ctx.lc;
      final s = MediaQuery.sizeOf(ctx);
      return Dialog(
        backgroundColor: c.bg,
        insetPadding: const EdgeInsets.all(24),
        clipBehavior: Clip.antiAlias,
        child: SizedBox(
          width: width.clamp(320.0, s.width - 48),
          height: (s.height * 0.9).clamp(320.0, 820.0),
          child: MediaQuery.removePadding(context: ctx, removeTop: true, child: builder(ctx)),
        ),
      );
    },
  );
}

/// 编辑页框架：顶栏「取消 / 标题 / 保存」+ 滚动表单
class EditorFrame extends StatelessWidget {
  final String title;
  final VoidCallback? onSave;
  final String saveLabel;
  final bool saving;
  /// 为 null 时不显示取消（必须走完流程，如保存恢复码）
  final String? cancelLabel;
  final List<Widget> children;
  final double maxWidth;

  const EditorFrame({super.key, required this.title, this.onSave, this.saveLabel = '保存', this.saving = false, this.cancelLabel = '取消', required this.children, this.maxWidth = 640});

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    return Column(children: [
      LTopBar(
        titleText: title,
        centerTitle: true,
        divider: true,
        leading: [if (cancelLabel != null) LButton(cancelLabel!, kind: LButtonKind.ghost, onPressed: () => Navigator.maybePop(context))],
        actions: [
          if (onSave != null) LButton.primary(saving ? '保存中…' : saveLabel, loading: saving, onPressed: saving ? null : onSave),
        ],
      ),
      Expanded(
        child: ListView(
          padding: EdgeInsets.fromLTRB(c.desktop ? 20 : 16, 16, c.desktop ? 20 : 16, 32),
          children: [
            Center(
              child: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: maxWidth),
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  for (var i = 0; i < children.length; i++) ...[if (i > 0) const SizedBox(height: 16), children[i]],
                ]),
              ),
            ),
          ],
        ),
      ),
    ]);
  }
}

// ---------------- 表单 ----------------

/// 字段：标签 + 内容（标签旁可带 (i) 与右侧操作）
class Field extends StatelessWidget {
  final String label;
  final Widget child;
  final String? info;
  final Widget? trailing;
  const Field(this.label, {super.key, required this.child, this.info, this.trailing});

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
      Padding(
        padding: const EdgeInsets.only(left: 2, bottom: 6),
        child: Row(children: [
          Flexible(child: Text(label, style: TextStyle(fontSize: c.small + 1, color: c.text2, fontWeight: FontWeight.w500))),
          if (info != null) InfoTip(info!, size: 14),
          const Spacer(),
          ?trailing,
        ]),
      ),
      child,
    ]);
  }
}

/// 分组标题带右侧操作（「新建」「添加」「导入」）
class TitledGroup extends StatelessWidget {
  final String? title;
  final List<Widget> actions;
  final List<Widget> children;
  final Widget? footer;
  const TitledGroup({super.key, this.title, this.actions = const [], required this.children, this.footer});

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(14, 0, 6, 4),
        child: Row(children: [
          Expanded(child: Text(title ?? '', style: TextStyle(fontSize: c.small, color: c.text2, fontWeight: FontWeight.w500))),
          for (final a in actions) a,
        ]),
      ),
      LGroup(footer: footer, children: children),
    ]);
  }
}

/// 分组标题旁的小操作按钮（图标 + 文字，强调色）
class GroupAction extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  const GroupAction(this.icon, this.label, {super.key, this.onTap});

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    return Pressable(
      onTap: onTap,
      builder: (context, hovered, pressed) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(color: hovered || pressed ? c.hover : Colors.transparent, borderRadius: BorderRadius.circular(6)),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: 13, color: c.accent),
          const SizedBox(width: 4),
          Text(label, style: TextStyle(fontSize: c.small + 1, color: c.accent, fontWeight: FontWeight.w500)),
        ]),
      ),
    );
  }
}

/// 分组里的说明行（「正在加载…」「还没有…」）
class MutedRow extends StatelessWidget {
  final String text;
  const MutedRow(this.text, {super.key});

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: Text(text, style: TextStyle(fontSize: c.body, color: c.text2)),
    );
  }
}

/// 只读信息行：左键名，右值（可选择复制）
class InfoRow extends StatelessWidget {
  final String label;
  final String value;
  const InfoRow(this.label, this.value, {super.key});

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: 14, vertical: c.desktop ? 9 : 12),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(label, style: TextStyle(fontSize: c.body, color: c.text2)),
        const SizedBox(width: 16),
        Expanded(child: SelectableText(value.isEmpty ? '—' : value, textAlign: TextAlign.right, style: TextStyle(fontSize: c.body, color: c.text))),
      ]),
    );
  }
}

/// 红色错误条
class ErrorBar extends StatelessWidget {
  final String text;
  const ErrorBar(this.text, {super.key});

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      decoration: BoxDecoration(color: c.danger.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(LimonRadius.control)),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Padding(padding: const EdgeInsets.only(top: 2), child: Icon(LIcons.alert, size: 15, color: c.danger)),
        const SizedBox(width: 8),
        Expanded(child: SelectableText(text, style: TextStyle(fontSize: c.body, color: c.danger))),
      ]),
    );
  }
}

/// 小标签（系统、本机、HTTP、信任、看图…）
class LTag extends StatelessWidget {
  final String text;
  final Color? color;
  final bool filled;
  const LTag(this.text, {super.key, this.color, this.filled = false});

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    final col = color ?? c.text2;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(
        color: filled ? col.withValues(alpha: 0.14) : null,
        borderRadius: BorderRadius.circular(5),
        border: filled ? null : Border.all(color: col.withValues(alpha: 0.5)),
      ),
      child: Text(text, style: TextStyle(fontSize: 11, color: col, fontWeight: FontWeight.w500, height: 1.35)),
    );
  }
}

/// 胶囊多选（worker、MCP、Skills）
class ToggleChip extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback? onTap;
  final IconData? icon;
  final Color? dot;
  const ToggleChip(this.label, {super.key, required this.selected, this.onTap, this.icon, this.dot});

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    final fg = selected ? c.onPrimary : c.text;
    return Pressable(
      onTap: onTap,
      builder: (context, hovered, pressed) => AnimatedContainer(
        duration: const Duration(milliseconds: 120),
        height: c.desktop ? 28 : 32,
        padding: const EdgeInsets.symmetric(horizontal: 11),
        decoration: BoxDecoration(
          color: selected ? c.primary : (hovered || pressed ? c.hover : c.bg2),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: selected ? c.primary : c.divider),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          if (icon != null) ...[Icon(icon, size: 13, color: fg), const SizedBox(width: 5)],
          Text(label, style: TextStyle(fontSize: c.small + 1, color: fg, fontWeight: selected ? FontWeight.w600 : FontWeight.w400)),
          if (dot != null) ...[const SizedBox(width: 6), StatusDot(dot!, size: 6)],
        ]),
      ),
    );
  }
}

/// 自动换行的一排
class Flow0 extends StatelessWidget {
  final List<Widget> children;
  const Flow0(this.children, {super.key});

  @override
  Widget build(BuildContext context) => Wrap(spacing: 6, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: children);
}

/// 大文本框（提示词、正文、指令）
class BigEditor extends StatelessWidget {
  final TextEditingController controller;
  final bool mono;
  final int minLines;
  final String? placeholder;
  final bool enabled;
  final ValueChanged<String>? onChanged;
  const BigEditor({super.key, required this.controller, this.mono = false, this.minLines = 8, this.placeholder, this.enabled = true, this.onChanged});

  @override
  Widget build(BuildContext context) => LTextField(
        controller: controller,
        minLines: minLines,
        maxLines: minLines + 16,
        monospace: mono,
        placeholder: placeholder,
        enabled: enabled,
        onChanged: onChanged,
        keyboardType: TextInputType.multiline,
      );
}

/// 键值对列表编辑（环境变量、请求头）
class KvEditor extends StatefulWidget {
  final List<KeyValue> initial;
  final ValueChanged<List<KeyValue>> onChanged;
  final String keyHint;
  final String valueHint;
  const KvEditor({super.key, required this.initial, required this.onChanged, this.keyHint = '名称', this.valueHint = '值'});

  @override
  State<KvEditor> createState() => _KvEditorState();
}

class _KvEditorState extends State<KvEditor> {
  late final List<(TextEditingController, TextEditingController)> _rows = [
    for (final kv in widget.initial) (TextEditingController(text: kv.key), TextEditingController(text: kv.value)),
  ];

  void _emit() => widget.onChanged([for (final r in _rows) KeyValue(r.$1.text.trim(), r.$2.text)]);

  @override
  void dispose() {
    for (final r in _rows) {
      r.$1.dispose();
      r.$2.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      for (final r in _rows)
        Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Row(children: [
            Expanded(flex: 2, child: LTextField(controller: r.$1, placeholder: widget.keyHint, monospace: true, onChanged: (_) => _emit())),
            const SizedBox(width: 6),
            Expanded(flex: 3, child: LTextField(controller: r.$2, placeholder: widget.valueHint, monospace: true, onChanged: (_) => _emit())),
            LIconButton(LIcons.close, tooltip: '删除', onPressed: () {
              setState(() => _rows.remove(r));
              _emit();
            }),
          ]),
        ),
      Align(
        alignment: Alignment.centerLeft,
        child: GroupAction(LIcons.plus, '添加', onTap: () => setState(() => _rows.add((TextEditingController(), TextEditingController())))),
      ),
    ]);
  }
}

// ---------------- 下拉选择 ----------------

/// 宽屏在控件旁弹出，手机从底部弹出
Future<T?> pickFrom<T>(BuildContext context, {required String title, required WidgetBuilder builder, double width = 300}) {
  if (MediaQuery.sizeOf(context).width >= 600) {
    return showAnchored<T>(context, width: width, builder: builder);
  }
  return showLimonSheet<T>(context, title: title, builder: builder);
}

/// 选择列表的一项
class PickItem extends StatelessWidget {
  final Widget? leading;
  final String title;
  final String? subtitle;
  final bool selected;
  final bool enabled;
  final Widget? trailing;
  final VoidCallback onTap;
  const PickItem({super.key, this.leading, required this.title, this.subtitle, this.selected = false, this.enabled = true, this.trailing, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    return Opacity(
      opacity: enabled ? 1 : 0.45,
      child: Pressable(
        onTap: enabled ? onTap : null,
        builder: (context, hovered, pressed) => Container(
          margin: const EdgeInsets.symmetric(horizontal: 4),
          constraints: BoxConstraints(minHeight: c.desktop ? 32 : 46),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(color: hovered || pressed ? c.hover : Colors.transparent, borderRadius: BorderRadius.circular(6)),
          child: Row(children: [
            if (leading != null) ...[leading!, const SizedBox(width: 10)],
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: c.body, color: c.text, fontWeight: selected ? FontWeight.w600 : FontWeight.w400)),
                if (subtitle != null && subtitle!.isNotEmpty) Text(subtitle!, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: c.small, color: c.text2)),
              ]),
            ),
            if (trailing != null) ...[const SizedBox(width: 8), trailing!],
            if (selected) ...[const SizedBox(width: 8), Icon(LIcons.check, size: 15, color: c.accent)],
          ]),
        ),
      ),
    );
  }
}

/// 选择列表的分组标题
class PickHeader extends StatelessWidget {
  final String text;
  const PickHeader(this.text, {super.key});

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 4),
      child: Text(text, style: TextStyle(fontSize: c.small, color: c.text2, fontWeight: FontWeight.w500)),
    );
  }
}

/// 下拉选择：显示当前值，点开列出选项（可分组：标签为 null 的项作为分组标题）
class LSelect<T> extends StatelessWidget {
  final List<(T, String)> items;
  final T value;
  final ValueChanged<T>? onChanged;
  final String title;
  final double width;
  final bool expand;

  /// 不能选的项（置灰）
  final Set<T> disabled;
  const LSelect({super.key, required this.items, required this.value, this.onChanged, this.title = '选择', this.width = 260, this.expand = false, this.disabled = const {}});

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    final cur = items.where((e) => e.$1 == value).firstOrNull?.$2 ?? '';
    final enabled = onChanged != null;
    return Builder(
      builder: (bctx) => Opacity(
        opacity: enabled ? 1 : 0.45,
        child: Pressable(
          onTap: !enabled
              ? null
              : () async {
                  final v = await pickFrom<_Picked<T>>(bctx, title: title, width: width, builder: (ctx) {
                    return ListView(shrinkWrap: true, padding: const EdgeInsets.symmetric(vertical: 4), children: [
                      for (final it in items) PickItem(title: it.$2, selected: it.$1 == value, enabled: !disabled.contains(it.$1), onTap: () => Navigator.pop(ctx, _Picked(it.$1))),
                    ]);
                  });
                  if (v != null) onChanged!(v.value);
                },
          builder: (context, hovered, pressed) => Container(
            height: c.controlHeight,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            decoration: BoxDecoration(
              color: hovered || pressed ? c.hover : c.bg2,
              borderRadius: BorderRadius.circular(LimonRadius.control),
              border: Border.all(color: c.divider),
            ),
            child: Row(mainAxisSize: expand ? MainAxisSize.max : MainAxisSize.min, children: [
              Flexible(
                fit: expand ? FlexFit.tight : FlexFit.loose,
                child: Text(cur, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: c.body, color: c.text)),
              ),
              const SizedBox(width: 6),
              Icon(LIcons.chevronDown, size: 14, color: c.text2),
            ]),
          ),
        ),
      ),
    );
  }
}

class _Picked<T> {
  final T value;
  const _Picked(this.value);
}

/// 时 : 分
class TimeSelect extends StatelessWidget {
  final int hour;
  final int minute;
  final void Function(int h, int m) onChanged;
  const TimeSelect({super.key, required this.hour, required this.minute, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    String two(int n) => n.toString().padLeft(2, '0');
    return Row(mainAxisSize: MainAxisSize.min, children: [
      LSelect<int>(title: '时', width: 120, items: [for (var h = 0; h < 24; h++) (h, two(h))], value: hour, onChanged: (h) => onChanged(h, minute)),
      Padding(padding: const EdgeInsets.symmetric(horizontal: 6), child: Text(':', style: TextStyle(color: context.lc.text2, fontSize: context.lc.body))),
      LSelect<int>(title: '分', width: 120, items: [for (var m = 0; m < 60; m++) (m, two(m))], value: minute, onChanged: (m) => onChanged(hour, m)),
    ]);
  }
}

/// 日期 + 时间（「一次」的执行时间）
class DateTimeSelect extends StatelessWidget {
  final DateTime value;
  final ValueChanged<DateTime> onChanged;
  const DateTimeSelect({super.key, required this.value, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    final v = value;
    return Wrap(spacing: 10, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
      Builder(
        builder: (bctx) => Pressable(
          onTap: () async {
            final d = await pickFrom<DateTime>(bctx, title: '日期', width: 300, builder: (ctx) => _Calendar(initial: v));
            if (d != null) onChanged(DateTime(d.year, d.month, d.day, v.hour, v.minute));
          },
          builder: (context, hovered, pressed) => Container(
            height: c.controlHeight,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            decoration: BoxDecoration(color: hovered || pressed ? c.hover : c.bg2, borderRadius: BorderRadius.circular(LimonRadius.control), border: Border.all(color: c.divider)),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(LucideIcons.calendar, size: 15, color: c.text2),
              const SizedBox(width: 8),
              Text('${v.year}年${v.month}月${v.day}日', style: TextStyle(fontSize: c.body, color: c.text)),
            ]),
          ),
        ),
      ),
      TimeSelect(hour: v.hour, minute: v.minute, onChanged: (h, m) => onChanged(DateTime(v.year, v.month, v.day, h, m))),
    ]);
  }
}

class _Calendar extends StatefulWidget {
  final DateTime initial;
  const _Calendar({required this.initial});

  @override
  State<_Calendar> createState() => _CalendarState();
}

class _CalendarState extends State<_Calendar> {
  late DateTime _month = DateTime(widget.initial.year, widget.initial.month);

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    final today = limonNow();
    final first = DateTime(_month.year, _month.month);
    final lead = first.weekday - 1; // 周一在前
    final days = DateTime(_month.year, _month.month + 1, 0).day;
    final cells = <Widget>[
      for (final w in const ['一', '二', '三', '四', '五', '六', '日'])
        Center(child: Text(w, style: TextStyle(fontSize: c.small, color: c.text2))),
      for (var i = 0; i < lead; i++) const SizedBox.shrink(),
      for (var d = 1; d <= days; d++)
        Builder(builder: (_) {
          final day = DateTime(_month.year, _month.month, d);
          final past = day.isBefore(DateTime(today.year, today.month, today.day));
          final sel = day.year == widget.initial.year && day.month == widget.initial.month && day.day == widget.initial.day;
          return Pressable(
            onTap: past ? null : () => Navigator.pop(context, day),
            builder: (context, hovered, pressed) => Container(
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: sel ? c.primary : (hovered ? c.hover : Colors.transparent),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text('$d', style: TextStyle(fontSize: c.body, color: sel ? c.onPrimary : (past ? c.text2.withValues(alpha: 0.5) : c.text))),
            ),
          );
        }),
    ];
    return Padding(
      padding: const EdgeInsets.all(10),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Row(children: [
          LIconButton(LIcons.chevronLeft, tooltip: '上个月', onPressed: () => setState(() => _month = DateTime(_month.year, _month.month - 1))),
          Expanded(child: Center(child: Text('${_month.year}年${_month.month}月', style: TextStyle(fontSize: c.body, fontWeight: FontWeight.w600, color: c.text)))),
          LIconButton(LIcons.chevronRight, tooltip: '下个月', onPressed: () => setState(() => _month = DateTime(_month.year, _month.month + 1))),
        ]),
        const SizedBox(height: 6),
        GridView.count(crossAxisCount: 7, shrinkWrap: true, physics: const NeverScrollableScrollPhysics(), childAspectRatio: 1.15, children: cells),
      ]),
    );
  }
}

// ---------------- 文件 ----------------

/// 保存下载的内容：桌面弹「存储为」，手机存到应用文档目录
Future<void> saveBytes(BuildContext context, Uint8List data, String name) async {
  final app = Scope.read<AppState>(context);
  try {
    if (isDesktopPlatform) {
      final loc = await getSaveLocation(suggestedName: name);
      if (loc == null) return;
      await File(loc.path).writeAsBytes(data);
      app.showToast('已保存');
      return;
    }
    final dir = await getApplicationDocumentsDirectory();
    final f = File('${dir.path}/$name');
    await f.writeAsBytes(data);
    app.showToast('已保存到 ${f.path}');
  } catch (e) {
    app.showToast('保存失败：$e');
  }
}

/// 选文件（读进内存）；[extensions] 为空时任何类型
Future<List<(String, Uint8List)>> pickFiles({List<String> extensions = const [], bool multiple = true}) async {
  final groups = extensions.isEmpty
      ? const <XTypeGroup>[]
      : [XTypeGroup(label: extensions.join('/'), extensions: extensions, uniformTypeIdentifiers: extensions.contains('zip') ? const ['public.zip-archive'] : null, mimeTypes: extensions.contains('zip') ? const ['application/zip'] : null)];
  final files = multiple ? await openFiles(acceptedTypeGroups: groups) : [?await openFile(acceptedTypeGroups: groups)];
  return [for (final f in files) (f.name, await f.readAsBytes())];
}

/// URL 路径里的一段（Skill 附件的相对路径按段编码，保留 /）
String encodePath(String p) => p.split('/').map(Uri.encodeComponent).join('/');

/// 接口错误的显示文字
String errText(Object e) => e is LimonError ? e.message : e.toString();

// ---------------- 图标与颜色 ----------------

/// 电脑图标：按系统区分
IconData osIcon(String os) {
  final s = os.toLowerCase();
  if (s.contains('mac') || s.contains('darwin')) return LucideIcons.laptop;
  if (s.contains('win')) return LucideIcons.monitor;
  return LucideIcons.squareTerminal;
}

String osLabel(String os) {
  final s = os.toLowerCase();
  if (s.contains('mac') || s.contains('darwin')) return 'macOS';
  if (s.contains('win')) return 'Windows';
  if (s.contains('linux')) return 'Linux';
  return os;
}

/// 「最后在线 …」
String lastSeenText(int ms) => ms > 0 ? '最后在线 ${fmtTime(ms)}' : '从未在线';

/// 带时刻的时间：今天 HH:mm / 昨天 HH:mm / 明天 HH:mm / M月d日 HH:mm / yyyy年M月d日 HH:mm
String fmtDateTime(int ms) {
  if (ms <= 0) return '';
  final d = DateTime.fromMillisecondsSinceEpoch(ms);
  final n = limonNow();
  String two(int x) => x.toString().padLeft(2, '0');
  final hmS = '${two(d.hour)}:${two(d.minute)}';
  final days = DateTime(d.year, d.month, d.day).difference(DateTime(n.year, n.month, n.day)).inDays;
  if (days == 0) return '今天 $hmS';
  if (days == -1) return '昨天 $hmS';
  if (days == 1) return '明天 $hmS';
  if (d.year == n.year) return '${d.month}月${d.day}日 $hmS';
  return '${d.year}年${d.month}月${d.day}日 $hmS';
}

/// 思考等级档位的中文名（空 = 模型默认）
String effortLabel(String e) => switch (e) {
      '' => '模型默认',
      'none' => '关闭',
      'minimal' => '最少',
      'low' => '低',
      'medium' => '中',
      'high' => '高',
      'xhigh' => '很高',
      'max' => '最高',
      _ => e,
    };

/// 智能体可选的图标（docs/platform.md 1.1，40 个，各端同一张表）
const agentIcons = <String, IconData>{
  'bot': LucideIcons.bot,
  'sparkles': LucideIcons.sparkles,
  'code': LucideIcons.code,
  'terminal': LucideIcons.terminal,
  'languages': LucideIcons.languages,
  'book-open': LucideIcons.bookOpen,
  'pen-line': LucideIcons.penLine,
  'file-text': LucideIcons.fileText,
  'search': LucideIcons.search,
  'globe': LucideIcons.globe,
  'brain': LucideIcons.brain,
  'lightbulb': LucideIcons.lightbulb,
  'calculator': LucideIcons.calculator,
  'chart-line': LucideIcons.chartLine,
  'database': LucideIcons.database,
  'server': LucideIcons.server,
  'monitor': LucideIcons.monitor,
  'cpu': LucideIcons.cpu,
  'shield': LucideIcons.shield,
  'wrench': LucideIcons.wrench,
  'palette': LucideIcons.palette,
  'image': LucideIcons.image,
  'camera': LucideIcons.camera,
  'music': LucideIcons.music,
  'mail': LucideIcons.mail,
  'calendar': LucideIcons.calendar,
  'clock': LucideIcons.clock,
  'briefcase': LucideIcons.briefcase,
  'graduation-cap': LucideIcons.graduationCap,
  'heart': LucideIcons.heart,
  'star': LucideIcons.star,
  'rocket': LucideIcons.rocket,
  'map': LucideIcons.map,
  'shopping-cart': LucideIcons.shoppingCart,
  'messages-square': LucideIcons.messagesSquare,
  'list-checks': LucideIcons.listChecks,
  'folder': LucideIcons.folder,
  'user': LucideIcons.user,
  'flask-conical': LucideIcons.flaskConical,
  'scale': LucideIcons.scale,
};

/// 智能体颜色（docs/platform.md 1.1）
const agentColors = <(String, String, Color)>[
  ('lemon', '柠檬黄', Color(0xFFE0C200)),
  ('green', '绿', Color(0xFF3DB83A)),
  ('teal', '青', Color(0xFF14A3A3)),
  ('blue', '蓝', Color(0xFF2A62D6)),
  ('indigo', '靛', Color(0xFF5B5BD6)),
  ('purple', '紫', Color(0xFF9B51E0)),
  ('pink', '粉', Color(0xFFE5488A)),
  ('red', '红', Color(0xFFE5484D)),
  ('orange', '橙', Color(0xFFF08C00)),
  ('gray', '灰', Color(0xFF6B7280)),
];

Color agentColor(String? name) => (agentColors.where((e) => e.$1 == name).firstOrNull ?? agentColors.first).$3;

IconData agentIcon(String? name) => agentIcons[name] ?? LucideIcons.bot;

/// 智能体小图标：颜色圆角方块 + 白色线条图标；默认智能体 Limon（[agent] 为空）显示柠檬宝宝。
class AgentBadge extends StatelessWidget {
  final String? icon;
  final String? color;
  final double size;

  /// 为真时画默认智能体 Limon
  final bool limon;
  const AgentBadge({super.key, this.icon, this.color, this.size = 28}) : limon = false;
  const AgentBadge.limon({super.key, this.size = 28})
      : icon = null,
        color = null,
        limon = true;

  factory AgentBadge.of(AgentDef? a, {double size = 28}) => a == null ? AgentBadge.limon(size: size) : AgentBadge(icon: a.input.icon, color: a.input.color, size: size);

  @override
  Widget build(BuildContext context) {
    if (limon) return Mascot(size: size);
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(color: agentColor(color), borderRadius: BorderRadius.circular(size * 0.28)),
      child: Icon(agentIcon(icon), size: size * 0.58, color: Colors.white),
    );
  }
}

/// 一列控件之间留间距（分组之间 20）
List<Widget> spaced(List<Widget> l, [double gap = 20]) => [
      for (var i = 0; i < l.length; i++) ...[if (i > 0) SizedBox(height: gap), l[i]],
    ];

/// 一组键盘只收数字的输入
final digitsOnly = [FilteringTextInputFormatter.digitsOnly];
