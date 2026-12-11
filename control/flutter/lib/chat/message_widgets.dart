/// 消息流里的各种块：用户气泡（文字、附件、引用的文件、转发结果）、助手正文、思考过程、工具步骤组、确认卡片、notice、出错条；
/// 长按 / 右键菜单（复制、重试）。
library;

import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';

import '../models/models.dart';
import '../state/app_state.dart';
import '../state/scope.dart';
import '../state/session_controller.dart';
import '../ui/adaptive_shell.dart' show openSessionUi;
import '../ui/widgets.dart';
import '../viewer/viewer_item.dart';
import 'attachments.dart';
import 'blocks.dart';
import 'media.dart';
import 'message_text.dart';
import 'secret_card.dart';

/// 消息内容最大宽度（宽屏居中）
const chatMaxWidth = 760.0;

/// 每轮回复开头的头像与名字
class TurnHead extends StatelessWidget {
  final bool thinking;
  const TurnHead({super.key, this.thinking = false});

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    return Padding(
      padding: const EdgeInsets.only(top: 6, bottom: 6),
      child: Row(children: [
        const Mascot(size: 24),
        const SizedBox(width: 8),
        Text('Limon', style: TextStyle(fontSize: c.body - 1, fontWeight: FontWeight.w600, color: c.text)),
        if (thinking) ...[const SizedBox(width: 10), const ThinkingDots()],
      ]),
    );
  }
}

/// 柠檬宝宝
class Mascot extends StatelessWidget {
  final double size;
  const Mascot({super.key, this.size = 24});

  @override
  Widget build(BuildContext context) => Image.asset('assets/brand/limon-mascot.png', width: size, height: size, filterQuality: FilterQuality.medium);
}

/// 「思考中」三个跳动的点
class ThinkingDots extends StatefulWidget {
  const ThinkingDots({super.key});

  @override
  State<ThinkingDots> createState() => _ThinkingDotsState();
}

class _ThinkingDotsState extends State<ThinkingDots> with SingleTickerProviderStateMixin {
  late final AnimationController _a = AnimationController(vsync: this, duration: const Duration(milliseconds: 1200))..repeat();

  @override
  void dispose() {
    _a.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    return AnimatedBuilder(
      animation: _a,
      builder: (context, _) => Row(mainAxisSize: MainAxisSize.min, children: [
        for (var i = 0; i < 3; i++)
          Container(
            margin: const EdgeInsets.symmetric(horizontal: 2),
            width: 6,
            height: 6,
            decoration: BoxDecoration(
              color: c.text2.withValues(alpha: 0.35 + 0.65 * _dot(i)),
              shape: BoxShape.circle,
            ),
          ),
      ]),
    );
  }

  double _dot(int i) {
    final t = (_a.value - i * 0.18) % 1.0;
    return t < 0.4 ? (t < 0.2 ? t / 0.2 : (0.4 - t) / 0.2) : 0;
  }
}

/// 用户消息：右对齐气泡（文字、附件、引用的 worker 文件），下面是转发结果与时间
class UserBubble extends StatelessWidget {
  final Message m;
  final SessionController? ctl;
  const UserBubble(this.m, {super.key, this.ctl});

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    final app = Scope.read<AppState>(context);
    String wname(String id) => app.worker(id)?.name ?? '电脑';
    final fromUi = m.raw['ui_answer'] != null;
    final media = attachmentMedia(m.id, m.attachments);
    return Padding(
      padding: const EdgeInsets.only(top: 12, bottom: 4),
      child: Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
        LayoutBuilder(
          builder: (context, cons) => ConstrainedBox(
            constraints: BoxConstraints(maxWidth: cons.maxWidth * 0.82),
            child: MessageMenu(
              text: m.text,
              retry: ctl != null && _isLastUser(ctl!, m) ? ctl!.retry : null,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
                decoration: BoxDecoration(color: c.bg2, borderRadius: BorderRadius.circular(LimonRadius.bubble)),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                  if (m.text.isNotEmpty)
                    Row(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                      if (fromUi)
                        Padding(
                          padding: const EdgeInsets.only(top: 4, right: 8),
                          child: Tooltip(message: '来自组件', child: Icon(LucideIcons.mousePointerClick, size: 14, color: c.text2)),
                        ),
                      Flexible(child: ChatMarkdown(m.text, lineHeight: 1.55, group: () => media)),
                    ]),
                  if (m.attachments.isNotEmpty) ...[if (m.text.isNotEmpty) const SizedBox(height: 8), AttachmentView(m.id, m.attachments)],
                  if (m.refs.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    for (final r in m.refs)
                      Padding(padding: const EdgeInsets.only(top: 4), child: _RefChip(icon: r.isDir ? LIcons.folder : LIcons.file, worker: wname(r.workerId), path: r.path)),
                  ],
                ]),
              ),
            ),
          ),
        ),
        for (final d in m.delivered) _DeliveredLine(d, m, wname(d.workerId)),
        const SizedBox(height: 3),
        Text('${fmtMsgTime(m.createdAt)}${m.queued ? ' · 排队中' : ''}', style: TextStyle(fontSize: c.small - 1, color: c.text2)),
      ]),
    );
  }
}

bool _isLastUser(SessionController ctl, Message m) => ctl.messages.lastWhere((x) => x.role == MsgRole.user, orElse: () => m).id == m.id;

/// 引用的 worker 文件 / 文件夹：图标 + 电脑名 + 路径（等宽）
class _RefChip extends StatelessWidget {
  final IconData icon;
  final String worker;
  final String path;
  const _RefChip({required this.icon, required this.worker, required this.path});

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(color: c.bg, borderRadius: BorderRadius.circular(8), border: Border.all(color: c.divider)),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(icon, size: 13, color: c.text2),
        const SizedBox(width: 6),
        Text(worker, style: TextStyle(fontSize: c.small, color: c.text2)),
        const SizedBox(width: 6),
        Flexible(
          child: Text(path, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: c.small, color: c.text, fontFamily: monoFont, fontFamilyFallback: c.monoFallback)),
        ),
      ]),
    );
  }
}

/// 附件转发到 worker 的结果：「a.png 已存到 MacBook：~/Downloads/a.png」/「没有存到 …（原因）」
class _DeliveredLine extends StatelessWidget {
  final Delivered d;
  final Message m;
  final String worker;
  const _DeliveredLine(this.d, this.m, this.worker);

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    final a = m.attachments.where((x) => x.id == d.attachmentId).firstOrNull;
    final name = a?.name ?? '附件';
    final color = d.ok ? c.text2 : c.danger;
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(d.ok ? LIcons.check : LIcons.close, size: 13, color: d.ok ? c.success : c.danger),
        const SizedBox(width: 4),
        Flexible(
          child: Text.rich(
            TextSpan(style: TextStyle(fontSize: c.small, color: color), children: [
              TextSpan(text: '$name ${d.ok ? '已存到' : '没有存到'} $worker'),
              if (d.ok) ...[
                const TextSpan(text: '：'),
                TextSpan(text: d.path, style: TextStyle(fontFamily: monoFont, fontFamilyFallback: c.monoFallback)),
              ] else if (d.error.isNotEmpty)
                TextSpan(text: '（${d.error}）'),
            ]),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ]),
    );
  }
}

/// 长按（手机）/ 右键（电脑）菜单：复制整条消息、重试（最后一条用户消息）
class MessageMenu extends StatelessWidget {
  final String text;
  final VoidCallback? retry;
  final Widget child;
  const MessageMenu({super.key, required this.text, this.retry, required this.child});

  Future<void> _show(BuildContext context, Offset pos) async {
    final items = <LMenuItem<String>>[
      if (text.isNotEmpty) const LMenuItem('copy', '复制', icon: LIcons.copy),
      if (retry != null) const LMenuItem('retry', '重试', icon: LIcons.retry),
    ];
    if (items.isEmpty) return;
    final v = await showLimonMenu<String>(context, pos, items);
    if (!context.mounted) return;
    if (v == 'copy') {
      await Clipboard.setData(ClipboardData(text: text));
      if (context.mounted) Scope.read<AppState>(context).showToast('已复制');
    } else if (v == 'retry') {
      retry?.call();
    }
  }

  @override
  Widget build(BuildContext context) {
    if (text.isEmpty && retry == null) return child;
    Offset? down;
    return GestureDetector(
      onLongPressStart: isDesktopPlatform ? null : (d) => down = d.globalPosition,
      onLongPress: isDesktopPlatform
          ? null
          : () {
              HapticFeedback.selectionClick();
              _show(context, down ?? Offset.zero);
            },
      onSecondaryTapUp: (d) => _show(context, d.globalPosition),
      child: child,
    );
  }
}

class _Chip extends StatelessWidget {
  final IconData? icon;
  final String text;
  const _Chip({this.icon, required this.text});

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(color: c.dark ? c.hover : c.bg, borderRadius: BorderRadius.circular(6), border: Border.all(color: c.divider)),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        if (icon != null) ...[Icon(icon, size: 11, color: c.text2), const SizedBox(width: 3)],
        Flexible(child: Text(text, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: c.small - 1, color: c.text2))),
      ]),
    );
  }
}

/// 思考过程：默认折叠，点开展开
class ReasoningFold extends StatefulWidget {
  final String text;
  final bool initiallyOpen;
  const ReasoningFold(this.text, {super.key, this.initiallyOpen = false});

  @override
  State<ReasoningFold> createState() => _ReasoningFoldState();
}

class _ReasoningFoldState extends State<ReasoningFold> {
  late bool _open = widget.initiallyOpen;

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Pressable(
        onTap: () => setState(() => _open = !_open),
        builder: (context, hovered, pressed) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(LIcons.sparkles, size: 14, color: c.text2),
            const SizedBox(width: 6),
            Text('思考过程', style: TextStyle(fontSize: c.small + 1, color: hovered ? c.text : c.text2)),
            const SizedBox(width: 2),
            Icon(_open ? LIcons.chevronUp : LIcons.chevronDown, size: 14, color: c.text2),
          ]),
        ),
      ),
      if (_open)
        Container(
          margin: const EdgeInsets.only(top: 4, bottom: 6),
          padding: const EdgeInsets.only(left: 12),
          decoration: BoxDecoration(border: Border(left: BorderSide(color: c.divider, width: 2))),
          child: MessageText(widget.text, style: TextStyle(fontSize: c.body - 1, color: c.text2, height: 1.55)),
        ),
    ]);
  }
}

/// 助手正文：思考过程、Markdown、生成的图片、复制按钮
class AssistantText extends StatelessWidget {
  final Message m;
  const AssistantText(this.m, {super.key});

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    List<ViewerItem> group() => messageMedia(m.text, attachmentMedia(m.id, m.attachments));
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (m.reasoning.isNotEmpty) ReasoningFold(m.reasoning, key: ValueKey('r:${m.id}')),
        if (m.text.isNotEmpty) MessageMenu(text: m.text, child: MessageText(m.text, group: group)),
        if (m.attachments.isNotEmpty) ...[const SizedBox(height: 8), AttachmentView(m.id, m.attachments, large: true, group: group)],
        if (m.text.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: LIconButton(LIcons.copy, tooltip: '复制', size: 14, box: 26, color: c.text2, onPressed: () {
              Clipboard.setData(ClipboardData(text: m.text));
              Scope.read<AppState>(context).showToast('已复制');
            }),
          ),
      ]),
    );
  }
}

/// 流式中的这一轮
class LiveText extends StatelessWidget {
  final LiveRun live;
  const LiveText(this.live, {super.key});

  @override
  Widget build(BuildContext context) {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (live.reasoning.isNotEmpty) ReasoningFold(live.reasoning, key: ValueKey('live-r:${live.runId}:${live.text.isEmpty}'), initiallyOpen: live.text.isEmpty),
      if (live.text.isNotEmpty) MessageText(live.text, streaming: true),
    ]);
  }
}

/// 一组工具调用：3 个及以上折叠成「执行了 n 个步骤」
class StepsGroup extends StatelessWidget {
  final StepsBlock block;
  final SessionController ctl;
  final bool isLast;
  const StepsGroup(this.block, this.ctl, {super.key, this.isLast = false});

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    final n = block.steps.length;
    final gk = 'g:${block.id}';
    final open = ctl.expanded.contains(gk);
    final collapsed = n >= 3 && !open && !(isLast && ctl.busy);
    final failed = block.steps.where((s) => s.result != null && !s.result!.ok).length;
    Widget head(bool isOpen) => Pressable(
          onTap: () => ctl.toggleExpanded(gk),
          builder: (context, hovered, pressed) => Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(LIcons.steps, size: 15, color: c.text2),
              const SizedBox(width: 6),
              Text(isOpen ? '$n 个步骤' : '执行了 $n 个步骤${failed > 0 ? '，$failed 个失败' : ''}', style: TextStyle(fontSize: c.body - 1, color: hovered ? c.text : c.text2)),
              const SizedBox(width: 4),
              Icon(isOpen ? LIcons.chevronUp : LIcons.chevronDown, size: 14, color: c.text2),
            ]),
          ),
        );
    if (collapsed) return Padding(padding: const EdgeInsets.symmetric(vertical: 2), child: head(false));
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (n >= 3) Align(alignment: Alignment.centerLeft, child: head(true)),
        for (final s in block.steps) Padding(padding: const EdgeInsets.only(bottom: 6), child: StepCard(s, ctl)),
      ]),
    );
  }
}

/// 一个工具调用：图标 + 中文说明 + worker + 摘要 + 状态；点开看参数与结果
class StepCard extends StatelessWidget {
  final ToolStep step;
  final SessionController ctl;
  const StepCard(this.step, this.ctl, {super.key});

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    final app = Scope.read<AppState>(context);
    final call = step.call;
    final r = step.result;
    final live = ctl.running[call.id];
    final status = r != null ? (r.ok ? StepStatus.ok : StepStatus.fail) : (live ?? (ctl.busy ? StepStatus.running : null));
    final open = ctl.expanded.contains(call.id);
    final title = toolTitle(call.name);
    final summary = call.summary.replaceFirst(title, '').trim();
    final worker = call.workerId == null ? null : app.worker(call.workerId!)?.name;
    return Container(
      decoration: BoxDecoration(
        color: c.dark ? c.bg2 : c.bg,
        borderRadius: BorderRadius.circular(LimonRadius.control),
        border: Border.all(color: status == StepStatus.fail ? c.danger.withValues(alpha: 0.4) : c.divider),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Pressable(
          onTap: () => ctl.toggleExpanded(call.id),
          builder: (context, hovered, pressed) => Container(
            color: hovered ? c.hover : Colors.transparent,
            padding: EdgeInsets.symmetric(horizontal: 10, vertical: c.desktop ? 7 : 9),
            child: Row(children: [
              Icon(LIcons.tool(call.name), size: 15, color: c.text2),
              const SizedBox(width: 8),
              Text(title, style: TextStyle(fontSize: c.body - 1, fontWeight: FontWeight.w500, color: c.text)),
              if (worker != null) ...[const SizedBox(width: 6), _Chip(text: worker)],
              const SizedBox(width: 8),
              Expanded(
                child: Text(summary, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: c.small + 1, color: c.text2, fontFamily: monoFont, fontFamilyFallback: c.monoFallback)),
              ),
              const SizedBox(width: 8),
              switch (status) {
                StepStatus.running => LSpinner(size: 14, color: c.text2),
                StepStatus.ok => Icon(LIcons.check, size: 15, color: c.success),
                StepStatus.fail => Icon(LIcons.close, size: 15, color: c.danger),
                null => const SizedBox(width: 14),
              },
            ]),
          ),
        ),
        if (r != null && r.attachments.isNotEmpty)
          Padding(padding: const EdgeInsets.fromLTRB(10, 0, 10, 8), child: AttachmentView('step:${call.id}', r.attachments)),
        if (open) _StepBody(call: call, result: r),
      ]),
    );
  }
}

class _StepBody extends StatefulWidget {
  final ToolCall call;
  final Message? result;
  const _StepBody({required this.call, this.result});

  @override
  State<_StepBody> createState() => _StepBodyState();
}

class _StepBodyState extends State<_StepBody> {
  bool _all = false;

  String _args() {
    try {
      final j = jsonDecode(widget.call.arguments.isEmpty ? '{}' : widget.call.arguments);
      if (j is Map) {
        final m = Map.of(j)..remove('worker');
        if (m.isEmpty) return '';
        return const JsonEncoder.withIndent('  ').convert(m);
      }
      return widget.call.arguments;
    } catch (_) {
      return widget.call.arguments;
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    final args = _args();
    final res = widget.result?.text ?? '';
    final lines = res.split('\n');
    final shown = !_all && lines.length > 50 ? lines.take(50).join('\n') : res;
    Widget label(String t) => Padding(padding: const EdgeInsets.only(top: 8, bottom: 4), child: Text(t, style: TextStyle(fontSize: c.small, color: c.text2, fontWeight: FontWeight.w500)));
    Widget pre(String t) => Container(
          width: double.infinity,
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(color: c.dark ? c.bg : c.bg2, borderRadius: BorderRadius.circular(8)),
          child: Text(t, style: TextStyle(fontFamily: monoFont, fontFamilyFallback: c.monoFallback, fontSize: c.small + 0.5, color: c.text, height: 1.45)),
        );
    return Container(
      decoration: BoxDecoration(border: Border(top: BorderSide(color: c.divider))),
      padding: const EdgeInsets.fromLTRB(10, 0, 10, 10),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (args.isNotEmpty) ...[label('参数'), pre(args)],
        if (res.isNotEmpty) ...[label('结果'), pre(shown)],
        if (!_all && lines.length > 50)
          Padding(padding: const EdgeInsets.only(top: 6), child: LLink('显示全部 ${lines.length} 行', onTap: () => setState(() => _all = true))),
        if (args.isEmpty && res.isEmpty) label(widget.result == null ? '等待结果' : '没有输出'),
      ]),
    );
  }
}

/// 确认卡片（黄色边框）
class ConfirmCard extends StatelessWidget {
  final ConfirmEntry entry;
  final SessionController ctl;
  const ConfirmCard(this.entry, this.ctl, {super.key});

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    final app = Scope.read<AppState>(context);
    final info = entry.info;
    final worker = info.workerId == null ? null : app.worker(info.workerId!)?.name;
    final detailed = (info.kind == 'task' || info.kind == 'skill' || info.kind == 'mcp') && info.details.isNotEmpty;
    final title = switch (info.kind) {
      'use_worker' => '引用 Worker ${worker ?? ''}？',
      'browser_site' => '访问网站',
      'browser_secret' => '填写登录信息',
      'task' => info.summary.isEmpty ? '定时任务' : info.summary,
      'skill' => info.summary.isEmpty ? 'Skill' : info.summary,
      'mcp' => info.summary.isEmpty ? 'MCP' : info.summary,
      _ => '需要确认',
    };
    final icon = switch (info.kind) {
      'browser_site' => LIcons.globe,
      'task' => LIcons.task,
      'skill' => LIcons.sparkles,
      'mcp' => LIcons.puzzle,
      _ => LIcons.shield,
    };
    final buttons = <Widget>[];
    if (entry.resolved) {
      final ok = entry.approved!;
      final word = info.secret != null ? (ok ? '已填写' : '已取消') : (ok ? '已允许' : '已拒绝');
      buttons.add(Text('$word${entry.by.isNotEmpty ? ' · 由 ${entry.by}' : ''}', style: TextStyle(fontSize: c.body - 1, color: ok ? c.success : c.text2, fontWeight: FontWeight.w500)));
    } else if (info.secret != null) {
      // 填写登录信息：表单与按钮由 SecretForm 画
    } else if (info.choices.isNotEmpty) {
      for (final ch in info.choices) {
        buttons.add(LButton(ch.label,
            kind: ch.primary ? LButtonKind.primary : (ch.danger ? LButtonKind.danger : LButtonKind.secondary),
            onPressed: entry.sending ? null : () => ctl.confirm(entry, approve: !ch.danger, choice: ch.value)));
      }
    } else {
      buttons.add(LButton(detailed ? '不要' : '拒绝', onPressed: entry.sending ? null : () => ctl.confirm(entry, approve: false)));
      buttons.add(LButton.primary(detailed ? '确认' : '允许', onPressed: entry.sending ? null : () => ctl.confirm(entry, approve: true)));
    }
    if (detailed && entry.resolved) {
      buttons
        ..clear()
        ..add(Text('${entry.approved! ? '已确认' : '没有写入'}${entry.by.isNotEmpty ? ' · 由 ${entry.by}' : ''}',
            style: TextStyle(fontSize: c.body - 1, color: entry.approved! ? c.success : c.text2, fontWeight: FontWeight.w500)));
    }
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 6),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: c.warning.withValues(alpha: c.dark ? 0.08 : 0.06),
        borderRadius: BorderRadius.circular(LimonRadius.card),
        border: Border.all(color: entry.resolved ? c.divider : c.warning, width: entry.resolved ? 1 : 1.5),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(icon, size: 16, color: c.warning),
          const SizedBox(width: 6),
          Flexible(child: Text(title, style: TextStyle(fontSize: c.body, fontWeight: FontWeight.w600, color: c.text))),
          if (worker != null && info.kind != 'use_worker') ...[const SizedBox(width: 8), _Chip(icon: LIcons.worker, text: worker)],
        ]),
        if (detailed) ...[const SizedBox(height: 8), TaskDetails(info.details)],
        if (info.tool.isNotEmpty && info.kind != 'use_worker' && !detailed) ...[
          const SizedBox(height: 6),
          Text(toolTitle(info.tool), style: TextStyle(fontSize: c.body - 1, color: c.text2)),
        ],
        if (info.summary.isNotEmpty && !detailed) ...[
          const SizedBox(height: 6),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(color: c.dark ? c.bg : c.bg2, borderRadius: BorderRadius.circular(8)),
            child: Text(info.summary, style: TextStyle(fontFamily: monoFont, fontFamilyFallback: c.monoFallback, fontSize: c.small + 0.5, color: c.text, height: 1.45)),
          ),
        ],
        if (info.reason.isNotEmpty && !detailed) ...[const SizedBox(height: 6), Text(info.reason, style: TextStyle(fontSize: c.body - 1, color: c.text))],
        if (info.secret != null && !entry.resolved) ...[const SizedBox(height: 10), SecretForm(entry, ctl)],
        if (buttons.isNotEmpty) const SizedBox(height: 10),
        if (buttons.isNotEmpty) Align(alignment: Alignment.centerRight, child: Wrap(alignment: WrapAlignment.end, spacing: 8, runSpacing: 8, children: buttons)),
      ]),
    );
  }
}

/// 定时任务确认卡片里的逐项设置：改过的项显示「原值 → 新值」
class TaskDetails extends StatelessWidget {
  final List<ConfirmDetail> details;
  const TaskDetails(this.details, {super.key});

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    final label = TextStyle(fontSize: c.small + 0.5, color: c.text2, height: 1.45);
    final value = TextStyle(fontSize: c.body - 1, color: c.text, height: 1.45);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
      decoration: BoxDecoration(color: c.dark ? c.bg : c.bg2, borderRadius: BorderRadius.circular(8)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        for (final d in details)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 3),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              SizedBox(width: 92, child: Text(d.label, style: label)),
              Expanded(
                child: d.old == null
                    ? SelectableText(d.value, style: value)
                    : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(d.old!.isEmpty ? '（空）' : d.old!, style: value.copyWith(color: c.text2, decoration: TextDecoration.lineThrough)),
                        const SizedBox(height: 2),
                        SelectableText(d.value.isEmpty ? '（空）' : d.value, style: value.copyWith(fontWeight: FontWeight.w600)),
                      ]),
              ),
            ]),
          ),
      ]),
    );
  }
}

/// 定时任务执行结果卡片（插在任务的管理会话里，docs/spec.md 8.3）
class TaskReportCard extends StatelessWidget {
  final TaskReport r;
  const TaskReportCard(this.r, {super.key});

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    final (word, color, icon) = switch (r.status) {
      'success' => ('执行完成', c.success, LIcons.check),
      'cancelled' => ('已取消', c.text2, LIcons.close),
      _ => ('执行失败', c.danger, LIcons.alert),
    };
    // 摘要常带 markdown（## 标题、**加粗**）：卡片里只显示去掉标记的纯文本，保留换行
    final body = stripMarkdown(r.status == 'success' ? r.summary : (r.error.isNotEmpty ? r.error : r.summary));
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 6),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: c.bg2,
        borderRadius: BorderRadius.circular(LimonRadius.card),
        border: Border.all(color: c.divider),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(LIcons.task, size: 16, color: c.text2),
          const SizedBox(width: 6),
          Expanded(
            child: Row(children: [
              Flexible(child: Text(r.taskName, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: c.body, fontWeight: FontWeight.w600, color: c.text))),
              const SizedBox(width: 8),
              Icon(icon, size: 14, color: color),
              const SizedBox(width: 3),
              Text(word, style: TextStyle(fontSize: c.small + 0.5, color: color, fontWeight: FontWeight.w500)),
            ]),
          ),
          const SizedBox(width: 8),
          Text(fmtMsgTime(r.startedAt), style: TextStyle(fontSize: c.small, color: c.text2)),
        ]),
        if (body.isNotEmpty) ...[
          const SizedBox(height: 8),
          Text(body, maxLines: 8, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: c.body - 1, color: c.text, height: 1.5)),
        ],
        if (r.sessionId != null) ...[
          const SizedBox(height: 8),
          LLink('查看这次执行', onTap: () => openSessionUi(context, r.sessionId!)),
        ],
      ]),
    );
  }
}

/// notice：居中小字灰色
class NoticeLine extends StatelessWidget {
  final String text;
  const NoticeLine(this.text, {super.key});

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Center(child: Text(text, textAlign: TextAlign.center, style: TextStyle(fontSize: c.small, color: c.text2))),
    );
  }
}

/// 出错红条 +「重试」
class ErrorBar extends StatelessWidget {
  final String message;
  final VoidCallback? onRetry;
  const ErrorBar(this.message, {super.key, this.onRetry});

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 8),
      padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
      decoration: BoxDecoration(
        color: c.danger.withValues(alpha: c.dark ? 0.14 : 0.08),
        borderRadius: BorderRadius.circular(LimonRadius.control),
        border: Border.all(color: c.danger.withValues(alpha: 0.35)),
      ),
      child: Row(children: [
        Icon(LIcons.alert, size: 16, color: c.danger),
        const SizedBox(width: 8),
        Expanded(child: Text(message, style: TextStyle(fontSize: c.body - 1, color: c.danger))),
        if (onRetry != null) ...[const SizedBox(width: 8), LButton('重试', icon: LIcons.retry, onPressed: onRetry)],
      ]),
    );
  }
}
