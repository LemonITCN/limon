/// 把消息列表整理成显示用的块（与旧渲染器 buildBlocks 同规则）：
/// 连续的工具调用合成一组步骤，工具结果挂到对应的调用上，show_ui 结果单独成块。
library;

import '../models/models.dart';

const showUiTool = 'show_ui';

class ToolStep {
  final ToolCall call;
  final Message? result;
  const ToolStep(this.call, this.result);
}

sealed class ChatBlock {
  /// 稳定的 key（列表复用、展开状态）
  String get key;
  const ChatBlock();
}

class UserBlock extends ChatBlock {
  final Message m;
  const UserBlock(this.m);
  @override
  String get key => 'u:${m.id}';
}

/// 助手正文（含思考过程、生成的图片）
class TextBlock extends ChatBlock {
  final Message m;
  const TextBlock(this.m);
  @override
  String get key => 't:${m.id}';
}

/// 只有图片的助手消息
class ImagesBlock extends ChatBlock {
  final Message m;
  const ImagesBlock(this.m);
  @override
  String get key => 'i:${m.id}';
}

class StepsBlock extends ChatBlock {
  final String id;
  final List<ToolStep> steps;
  StepsBlock(this.id, this.steps);
  @override
  String get key => 's:$id';
}

class NoticeBlock extends ChatBlock {
  final Message m;
  const NoticeBlock(this.m);
  @override
  String get key => 'n:${m.id}';
}

class CompactionBlock extends ChatBlock {
  final Message m;
  const CompactionBlock(this.m);
  @override
  String get key => 'c:${m.id}';
}

/// show_ui 交互组件（第 2 阶段渲染）
class UiBlock extends ChatBlock {
  final Message m;
  const UiBlock(this.m);
  @override
  String get key => 'ui:${m.id}';
}

/// 处理过的确认卡片：画在出现时最后一条消息之后（[buildBlocks] 的 anchors）
class ConfirmBlock<T> extends ChatBlock {
  final String id;
  final T entry;
  const ConfirmBlock(this.id, this.entry);
  @override
  String get key => 'cf:$id';
}

/// [anchors]：消息 ID → 要画在它后面的确认卡片（ID 与条目）；找不到锚点的放在最后。
List<ChatBlock> buildBlocks<T>(List<Message> msgs, {Map<String?, List<(String, T)>> anchors = const {}}) {
  final results = <String, Message>{};
  for (final m in msgs) {
    if (m.role == MsgRole.tool) results[m.toolCallId] = m;
  }
  final out = <ChatBlock>[];
  StepsBlock? cur;
  for (final m in msgs) {
    switch (m.role) {
      case MsgRole.tool:
        // 组件画在这条工具结果的位置；不带 ui 的 show_ui 结果（更新、校验失败）不显示
        final ui = m.ui;
        if (m.toolName == showUiTool && ui != null && ui['id'] != null && ui['component'] != null) {
          cur = null;
          out.add(UiBlock(m));
        }
      case MsgRole.assistant:
        if (m.reasoning.isNotEmpty || m.text.isNotEmpty) {
          cur = null;
          out.add(TextBlock(m));
        } else if (m.attachments.isNotEmpty) {
          cur = null;
          out.add(ImagesBlock(m));
        }
        final calls = m.toolCalls.where((c) => c.name != showUiTool);
        if (calls.isNotEmpty) {
          if (cur == null) {
            cur = StepsBlock(m.id, []);
            out.add(cur);
          }
          for (final c in calls) {
            cur.steps.add(ToolStep(c, results[c.id]));
          }
        }
      case MsgRole.user:
        cur = null;
        out.add(UserBlock(m));
      case MsgRole.notice:
        cur = null;
        out.add(NoticeBlock(m));
      case MsgRole.compaction:
        cur = null;
        out.add(CompactionBlock(m));
      case MsgRole.unknown:
        break;
    }
    final at = anchors[m.id];
    if (at != null) {
      cur = null;
      for (final (id, e) in at) {
        out.add(ConfirmBlock<T>(id, e));
      }
    }
  }
  final ids = {for (final m in msgs) m.id};
  for (final MapEntry(:key, :value) in anchors.entries) {
    if (key == null || !ids.contains(key)) {
      for (final (id, e) in value) {
        out.add(ConfirmBlock<T>(id, e));
      }
    }
  }
  return out;
}
