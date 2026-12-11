/// 定时任务编辑页的长文本：折叠的只读预览（前几行 + 渐隐，点开展开 / 收起）和单独的全屏文本编辑页，
/// 以及这几个页面共用的顶栏框架与动画参数。
library;

import 'package:limon_markdown/limon_markdown.dart';
import 'package:material_ui/material_ui.dart';

import '../ui/widgets.dart';
import 'kit.dart';
import 'skills_page.dart' show previewMarkdownStyle;

/// 这些页面里展开收起、出现消失的动画
const taskAnim = Duration(milliseconds: 200);
const taskCurve = Curves.easeOutCubic;

/// 出现 / 消失带高度与透明度过渡（错误条、可选的区块）
class TaskReveal extends StatelessWidget {
  final Widget? child;
  const TaskReveal({super.key, this.child});

  @override
  Widget build(BuildContext context) => AnimatedSize(
        duration: taskAnim,
        curve: taskCurve,
        alignment: Alignment.topCenter,
        child: AnimatedSwitcher(
          duration: taskAnim,
          switchInCurve: taskCurve,
          switchOutCurve: taskCurve,
          child: child ?? const SizedBox(width: double.infinity),
        ),
      );
}

/// 二级页框架：顶栏（左侧取消 / 返回、居中标题、右侧操作）+ 内容。内容自己处理滚动。
class TaskPageFrame extends StatelessWidget {
  final String title;
  final List<Widget> leading;
  final List<Widget> actions;
  final Widget body;
  const TaskPageFrame({super.key, required this.title, required this.leading, this.actions = const [], required this.body});

  @override
  Widget build(BuildContext context) => Column(children: [
        LTopBar(titleText: title, centerTitle: true, divider: true, leading: leading, actions: actions),
        Expanded(child: body),
      ]);
}

/// 「取消 / 关闭」文字按钮
Widget frameClose(BuildContext context, [String label = '取消']) => LButton(label, kind: LButtonKind.ghost, onPressed: () => Navigator.maybePop(context));

/// 返回箭头
Widget frameBack(BuildContext context) => LIconButton(LIcons.chevronLeft, tooltip: '返回', size: 22, onPressed: () => Navigator.maybePop(context));

/// 长文本字段：标签（可带 (i)）+ 右侧「编辑」+ 折叠预览
class TaskLongTextField extends StatelessWidget {
  final String label;
  final String? info;
  final String text;
  final String placeholder;
  final bool markdown;
  final VoidCallback onEdit;
  const TaskLongTextField(this.label, {super.key, this.info, required this.text, required this.placeholder, this.markdown = false, required this.onEdit});

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
      Padding(
        padding: const EdgeInsets.only(left: 2, bottom: 2),
        child: Row(children: [
          Text(label, style: TextStyle(fontSize: c.small + 1, color: c.text2, fontWeight: FontWeight.w500)),
          if (info != null) InfoTip(info!, size: 14),
          const Spacer(),
          GroupAction(LIcons.rename, '编辑', onTap: onEdit),
        ]),
      ),
      TaskTextPreview(text: text, placeholder: placeholder, markdown: markdown, onEmptyTap: onEdit),
    ]);
  }
}

/// 长文本的折叠预览：默认显示前 [lines] 行，超出部分渐隐；点内容或底部「展开 / 收起」切换。
/// 只读；编辑走 [openTaskTextEditor]。
class TaskTextPreview extends StatefulWidget {
  final String text;
  final String placeholder;

  /// 按 Markdown 渲染（任务笔记）
  final bool markdown;
  final int lines;

  /// 内容为空时点击（打开编辑）
  final VoidCallback? onEmptyTap;
  const TaskTextPreview({super.key, required this.text, this.placeholder = '未填写', this.markdown = false, this.lines = 4, this.onEmptyTap});

  @override
  State<TaskTextPreview> createState() => _TaskTextPreviewState();
}

class _TaskTextPreviewState extends State<TaskTextPreview> {
  bool _expanded = false;
  bool _overflow = false;

  @override
  void didUpdateWidget(TaskTextPreview old) {
    super.didUpdateWidget(old);
    if (old.text != widget.text) _expanded = false;
  }

  bool _onMetrics(ScrollMetricsNotification n) {
    // 只在折叠状态下判断是否超出（展开后没有高度限制，永远不超出）
    if (!_expanded) {
      final o = n.metrics.maxScrollExtent > 0.5;
      if (o != _overflow) setState(() => _overflow = o);
    }
    return true;
  }

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    final bg = c.dark ? c.bg2 : c.bg;
    const lineHeight = 1.5;
    final empty = widget.text.trim().isEmpty;
    final style = TextStyle(fontSize: c.body, color: c.text, height: lineHeight);
    final Widget content = empty
        ? Text(widget.placeholder, style: style.copyWith(color: c.text2))
        : widget.markdown
            ? LimonMarkdown(text: widget.text, style: previewMarkdownStyle(context))
            : Text(widget.text, style: style);
    final collapsedHeight = widget.lines * c.body * lineHeight + 1;
    final canToggle = !empty && (_overflow || _expanded);
    return Container(
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(LimonRadius.card), border: Border.all(color: c.divider)),
      clipBehavior: Clip.antiAlias,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
        Pressable(
          focusable: false,
          onTap: empty ? widget.onEmptyTap : (canToggle ? () => setState(() => _expanded = !_expanded) : null),
          builder: (context, hovered, pressed) => Padding(
            padding: EdgeInsets.fromLTRB(14, 11, 14, canToggle ? 4 : 11),
            child: Stack(children: [
              AnimatedSize(
                duration: taskAnim,
                curve: taskCurve,
                alignment: Alignment.topCenter,
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxHeight: _expanded ? double.infinity : collapsedHeight),
                  child: NotificationListener<ScrollMetricsNotification>(
                    onNotification: _onMetrics,
                    child: SingleChildScrollView(physics: const NeverScrollableScrollPhysics(), child: content),
                  ),
                ),
              ),
              // 折叠时底部渐隐
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                height: c.body * lineHeight * 1.6,
                child: IgnorePointer(
                  child: AnimatedOpacity(
                    duration: taskAnim,
                    curve: taskCurve,
                    opacity: _overflow && !_expanded ? 1 : 0,
                    child: DecoratedBox(
                      decoration: BoxDecoration(gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [bg.withValues(alpha: 0), bg])),
                    ),
                  ),
                ),
              ),
            ]),
          ),
        ),
        if (canToggle)
          Pressable(
            onTap: () => setState(() => _expanded = !_expanded),
            builder: (context, hovered, pressed) => AnimatedContainer(
              duration: const Duration(milliseconds: 150),
              curve: taskCurve,
              color: hovered || pressed ? c.hover : bg.withValues(alpha: 0),
              padding: const EdgeInsets.fromLTRB(14, 6, 14, 8),
              child: Row(children: [
                Text(_expanded ? '收起' : '展开', style: TextStyle(fontSize: c.small + 1, color: c.accent, fontWeight: FontWeight.w500)),
                const SizedBox(width: 2),
                AnimatedRotation(turns: _expanded ? 0.5 : 0, duration: taskAnim, curve: taskCurve, child: Icon(LIcons.chevronDown, size: 14, color: c.accent)),
              ]),
            ),
          ),
      ]),
    );
  }
}

/// 打开全屏文本编辑页（手机整屏、宽屏对话框）。[onSave] 不为 null 时保存按钮先调它（直接写服务器），
/// 成功才关闭；返回新文本，取消返回 null。
Future<String?> openTaskTextEditor(
  BuildContext context, {
  required String title,
  required String initial,
  String? placeholder,
  int? maxLength,
  bool mono = false,
  Future<void> Function(String text)? onSave,
}) =>
    openEditor<String>(
      context,
      (_) => TaskTextEditorPage(title: title, initial: initial, placeholder: placeholder, maxLength: maxLength, mono: mono, onSave: onSave),
      width: 760,
    );

class TaskTextEditorPage extends StatefulWidget {
  final String title;
  final String initial;
  final String? placeholder;
  final int? maxLength;
  final bool mono;
  final Future<void> Function(String text)? onSave;
  const TaskTextEditorPage({super.key, required this.title, required this.initial, this.placeholder, this.maxLength, this.mono = false, this.onSave});

  @override
  State<TaskTextEditorPage> createState() => _TaskTextEditorPageState();
}

class _TaskTextEditorPageState extends State<TaskTextEditorPage> {
  late final _ctl = TextEditingController(text: widget.initial);
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _ctl.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final text = _ctl.text;
    final max = widget.maxLength;
    if (max != null && text.characters.length > max) {
      setState(() => _error = '不能超过 $max 字');
      return;
    }
    if (widget.onSave != null) {
      setState(() {
        _busy = true;
        _error = null;
      });
      try {
        await widget.onSave!(text);
      } catch (e) {
        if (mounted) setState(() => _error = errText(e));
        return;
      } finally {
        if (mounted) setState(() => _busy = false);
      }
    }
    if (mounted) Navigator.pop(context, text);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    final max = widget.maxLength;
    return TaskPageFrame(
      title: widget.title,
      leading: [frameClose(context)],
      actions: [LButton.primary(_busy ? '保存中…' : '保存', loading: _busy, onPressed: _busy ? null : _save)],
      body: Padding(
        padding: EdgeInsets.fromLTRB(c.desktop ? 20 : 12, 12, c.desktop ? 20 : 12, 12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Expanded(child: TaskExpandingField(controller: _ctl, placeholder: widget.placeholder, mono: widget.mono, autofocus: true)),
          TaskReveal(child: _error == null ? null : Padding(padding: const EdgeInsets.only(top: 10), child: ErrorBar(_error!))),
          if (max != null)
            Padding(
              padding: const EdgeInsets.only(top: 6, right: 2),
              child: ListenableBuilder(
                listenable: _ctl,
                builder: (context, _) {
                  final n = _ctl.text.characters.length;
                  return Text('$n / $max', textAlign: TextAlign.right, style: TextStyle(fontSize: c.small, color: n > max ? c.danger : c.text2));
                },
              ),
            ),
        ]),
      ),
    );
  }
}

/// 撑满可用高度的多行输入框（样式同 [LTextField]）：键盘弹出时外层可用高度变小，输入区跟着变矮，内容在框内滚动。
class TaskExpandingField extends StatefulWidget {
  final TextEditingController controller;
  final String? placeholder;
  final bool mono;
  final bool autofocus;
  final ValueChanged<String>? onChanged;
  const TaskExpandingField({super.key, required this.controller, this.placeholder, this.mono = false, this.autofocus = false, this.onChanged});

  @override
  State<TaskExpandingField> createState() => _TaskExpandingFieldState();
}

class _TaskExpandingFieldState extends State<TaskExpandingField> {
  final _focus = FocusNode();

  @override
  void initState() {
    super.initState();
    _focus.addListener(_onFocus);
  }

  void _onFocus() => setState(() {});

  @override
  void dispose() {
    _focus.removeListener(_onFocus);
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    final focused = _focus.hasFocus;
    return AnimatedContainer(
      duration: const Duration(milliseconds: 150),
      curve: taskCurve,
      decoration: BoxDecoration(
        color: c.bg2,
        borderRadius: BorderRadius.circular(LimonRadius.control),
        border: Border.all(color: focused ? c.accent : c.divider, width: focused ? 1.5 : 1),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: TextField(
        controller: widget.controller,
        focusNode: _focus,
        autofocus: widget.autofocus,
        expands: true,
        minLines: null,
        maxLines: null,
        keyboardType: TextInputType.multiline,
        textAlignVertical: TextAlignVertical.top,
        autocorrect: false,
        onChanged: widget.onChanged,
        style: TextStyle(
          fontSize: c.body,
          color: c.text,
          height: 1.5,
          fontFamily: widget.mono ? monoFont : null,
          fontFamilyFallback: widget.mono ? c.monoFallback : null,
        ),
        cursorColor: c.accent,
        decoration: InputDecoration(
          isDense: true,
          border: InputBorder.none,
          contentPadding: const EdgeInsets.symmetric(vertical: 11),
          hintText: widget.placeholder,
          hintStyle: TextStyle(color: c.text2.withValues(alpha: 0.8), fontSize: c.body),
        ),
      ),
    );
  }
}
