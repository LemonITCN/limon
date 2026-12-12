/// 消息流：倒序列表（最新在底部），新内容到达时在底部就跟随；不在底部显示「回到底部」浮钮；滚到顶加载更早的消息。
library;

import 'package:material_ui/material_ui.dart';

import '../state/session_controller.dart';
import '../ui/widgets.dart';
import 'attachments.dart';
import 'blocks.dart';
import 'message_widgets.dart';
import 'ui_components/ui_view.dart';

class MessageList extends StatefulWidget {
  final SessionController ctl;

  /// 列表上方被顶栏盖住的高度（macOS 透明标题栏下内容延伸）
  final double topInset;
  const MessageList(this.ctl, {super.key, this.topInset = 0});

  @override
  State<MessageList> createState() => _MessageListState();
}

class _MessageListState extends State<MessageList> {
  final _scroll = ScrollController();
  bool _showToBottom = false;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scroll.hasClients) return;
    final p = _scroll.position;
    // 倒序列表：offset 0 是底部
    final away = p.pixels > 300;
    if (away != _showToBottom) setState(() => _showToBottom = away);
    if (p.pixels > p.maxScrollExtent - 400 && widget.ctl.hasMore && !widget.ctl.loadingMore) {
      widget.ctl.loadMore();
    }
  }

  void _toBottom() {
    if (!_scroll.hasClients) return;
    _scroll.animateTo(0, duration: const Duration(milliseconds: 250), curve: Curves.easeOut);
  }

  @override
  Widget build(BuildContext context) {
    final ctl = widget.ctl;
    return ListenableBuilder(
      listenable: ctl,
      builder: (context, _) {
        final rows = _rows(ctl);
        return Stack(children: [
          SelectionArea(
            child: ListView.builder(
              controller: _scroll,
              reverse: true,
              padding: EdgeInsets.fromLTRB(0, 12 + widget.topInset, 0, 16),
              itemCount: rows.length,
              // 倒序：第 0 项在最下面
              itemBuilder: (context, i) => _wrap(rows[rows.length - 1 - i]),
            ),
          ),
          Positioned(
            right: 0,
            left: 0,
            bottom: 12,
            child: IgnorePointer(
              ignoring: !_showToBottom,
              child: AnimatedOpacity(
                opacity: _showToBottom ? 1 : 0,
                duration: const Duration(milliseconds: 150),
                child: Center(child: _ToBottomButton(onTap: _toBottom)),
              ),
            ),
          ),
        ]);
      },
    );
  }

  /// 内容居中、限宽
  Widget _wrap(Widget child) => Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: chatMaxWidth),
          child: SizedBox(width: double.infinity, child: Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: child)),
        ),
      );

  /// 从上到下的行
  List<Widget> _rows(SessionController ctl) {
    final out = <Widget>[];
    if (ctl.loadingMore) {
      out.add(const Padding(padding: EdgeInsets.all(12), child: Center(child: LSpinner())));
    } else if (ctl.hasMore) {
      out.add(Center(child: LLink('加载更早的消息', onTap: ctl.loadMore)));
    }
    // 处理过的确认卡片留在消息流里原来的位置；没处理的画在尾部（等用户点）
    final anchors = <String?, List<(String, ConfirmEntry)>>{};
    for (final e in ctl.confirms.where((e) => e.resolved)) {
      (anchors[e.anchor] ??= []).add((e.info.id, e));
    }
    // 还没进对话的插话 / 排队消息不进消息流，画在尾部最下面（AI 正在输出的内容之后）
    final blocks = buildBlocks<ConfirmEntry>(ctl.messages.where((m) => !m.queued).toList(), anchors: anchors);
    final lastSteps = blocks.whereType<StepsBlock>().lastOrNull;
    var needHead = true;
    for (final b in blocks) {
      if (b is UserBlock) {
        needHead = true;
      } else if (needHead && (b is TextBlock || b is ImagesBlock || b is StepsBlock || b is UiBlock)) {
        out.add(TurnHead(key: ValueKey('h:${b.key}')));
        needHead = false;
      }
      out.add(KeyedSubtree(key: ValueKey(b.key), child: _block(b, ctl, b == lastSteps)));
    }
    // 尾部：流式内容、确认卡片、思考中、出错条
    out.add(ListenableBuilder(
      key: const ValueKey('tail'),
      listenable: ctl.live,
      builder: (context, _) => _Tail(ctl: ctl, needHead: needHead),
    ));
    return out;
  }

  Widget _block(ChatBlock b, SessionController ctl, bool isLastSteps) => switch (b) {
        UserBlock(:final m) => UserBubble(m, ctl: ctl),
        TextBlock(:final m) => AssistantText(m),
        ImagesBlock(:final m) => Padding(padding: const EdgeInsets.only(bottom: 4), child: AttachmentView(m.id, m.attachments, large: true)),
        StepsBlock() => StepsGroup(b, ctl, isLast: isLastSteps),
        NoticeBlock(:final m) => m.taskReport == null ? NoticeLine(m.text) : TaskReportCard(m.taskReport!),
        CompactionBlock() => const NoticeLine('较早的内容已压缩为摘要'),
        UiBlock(:final m) => UiComponentView(ui: m.ui!, ctl: ctl, scope: m.id),
        ConfirmBlock(:final entry) => ConfirmCard(entry as ConfirmEntry, ctl),
      };
}

class _Tail extends StatelessWidget {
  final SessionController ctl;
  final bool needHead;
  const _Tail({required this.ctl, required this.needHead});

  @override
  Widget build(BuildContext context) {
    final live = ctl.live;
    final children = <Widget>[];
    if (!live.isEmpty) {
      if (needHead) children.add(const TurnHead());
      children.add(LiveText(live));
    }
    for (final e in ctl.confirms.where((e) => !e.resolved)) {
      children.add(ConfirmCard(e, ctl, key: ValueKey('cf:${e.info.id}')));
    }
    final waiting = ctl.confirms.any((e) => !e.resolved);
    if (ctl.busy && live.text.isEmpty && !waiting) {
      children.add(needHead && live.reasoning.isEmpty ? const TurnHead(thinking: true) : const Padding(padding: EdgeInsets.symmetric(vertical: 8), child: ThinkingDots()));
    }
    if (ctl.error.isNotEmpty) children.add(ErrorBar(ctl.error, onRetry: ctl.retry));
    for (final m in ctl.messages.where((m) => m.queued)) {
      children.add(SizedBox(width: double.infinity, child: Opacity(opacity: 0.75, child: UserBubble(m, ctl: ctl, key: ValueKey('q:${m.id}')))));
    }
    if (children.isEmpty) return const SizedBox.shrink();
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: children);
  }
}

class _ToBottomButton extends StatelessWidget {
  final VoidCallback onTap;
  const _ToBottomButton({required this.onTap});

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    return Pressable(
      onTap: onTap,
      tooltip: '回到底部',
      builder: (context, hovered, pressed) => Container(
        width: 34,
        height: 34,
        decoration: BoxDecoration(
          color: hovered ? c.hover : (c.dark ? c.bg2 : c.bg),
          shape: BoxShape.circle,
          border: Border.all(color: c.divider),
          boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.12), blurRadius: 10, offset: const Offset(0, 3))],
        ),
        child: Icon(LIcons.arrowDown, size: 17, color: c.text),
      ),
    );
  }
}
