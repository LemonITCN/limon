/// 会话页（docs/ui.md 3.6）：顶栏、消息流、输入区；新会话显示示例提示；≥ 1200 宽可开右侧「会话设置」面板。
library;

import 'package:material_ui/material_ui.dart';

import '../chat/composer.dart';
import '../chat/message_list.dart';
import '../chat/message_widgets.dart' show Mascot;
import '../platform/attach_input.dart' show AttachmentDropTarget;
import '../platform/browser/browser_view.dart' show BrowserAiTip, BrowserSidePanel, BrowserTopButton;
import '../state/app_state.dart';
import '../state/scope.dart';
import '../state/session_controller.dart';
import '../ui/adaptive_shell.dart';
import '../ui/widgets.dart';
import 'agents_page.dart' show AgentPickerRow, IncognitoSwitch, agentGreeting;
import 'session_list.dart' show sessionAction, sessionMenuItems;
import 'session_settings.dart';

class SessionPage extends StatefulWidget {
  /// 会话 ID 或 `new:<n>`
  final String sessionKey;
  const SessionPage({super.key, required this.sessionKey});

  @override
  State<SessionPage> createState() => _SessionPageState();
}

class _SessionPageState extends State<SessionPage> {
  late SessionController ctl;
  bool _panel = false;

  @override
  void initState() {
    super.initState();
    ctl = Scope.read<AppState>(context).controller(widget.sessionKey);
    ctl.activate();
  }

  @override
  void didUpdateWidget(SessionPage old) {
    super.didUpdateWidget(old);
    if (old.sessionKey != widget.sessionKey) {
      final next = Scope.read<AppState>(context).controller(widget.sessionKey);
      if (next != ctl) {
        ctl.deactivate();
        ctl = next;
        ctl.activate();
      }
    }
  }

  @override
  void dispose() {
    ctl.deactivate();
    super.dispose();
  }

  Future<void> _rename() async {
    final s = ctl.session;
    if (s == null) return;
    await sessionAction(context, s, 'rename');
  }

  void _settings(bool wide) {
    if (wide) {
      setState(() => _panel = !_panel);
    } else {
      openSessionSettingsSheet(context, ctl);
    }
  }

  @override
  Widget build(BuildContext context) {
    final shell = ShellScope.of(context);
    final c = context.lc;
    return ListenableBuilder(
      listenable: ctl,
      builder: (context, _) {
        final s = ctl.session;
        final wide = shell.width >= 1200;
        final empty = ctl.isNew && ctl.messages.isEmpty && !ctl.busy;
        return Column(children: [
          LTopBar(
            leftInset: shell.mainLeftInset,
            leading: shell.leading(context, showNew: true),
            title: Row(mainAxisSize: MainAxisSize.min, children: [
              Flexible(
                child: Text(ctl.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: c.desktop ? 15 : c.title, fontWeight: FontWeight.w600, color: c.text)),
              ),
              if (ctl.busy) ...[const SizedBox(width: 8), LSpinner(size: 12, color: c.text2, stroke: 1.6)],
            ]),
            onTitleTap: s == null ? null : _rename,
            centerTitle: shell.phone,
            actions: [
              BrowserTopButton(phone: shell.phone),
              LIconButton(LIcons.sessionSettings, tooltip: '会话设置', selected: wide && _panel, onPressed: () => _settings(wide)),
              if (s != null)
                Builder(
                  builder: (bctx) => LIconButton(LIcons.more, tooltip: '更多', onPressed: () async {
                    final a = await showMenuBelow<String>(bctx, sessionMenuItems(s));
                    if (a != null && context.mounted) await sessionAction(context, s, a);
                  }),
                ),
            ],
          ),
          Expanded(
            child: Row(children: [
              Expanded(
                child: AttachmentDropTarget(
                  ctl: ctl,
                  child: Column(children: [
                  if (shell.phone) const BrowserAiTip(),
                  Expanded(
                    child: ctl.deleted
                        ? const EmptyView(icon: LIcons.chat, title: '这个会话已删除')
                        : empty
                            ? NewSessionView(ctl: ctl)
                            : (!ctl.loaded && ctl.loading)
                                ? const LoadingView()
                                : MessageList(ctl),
                  ),
                  if (!ctl.deleted) Composer(ctl),
                  ]),
                ),
              ),
              // 会话设置面板：从右侧展开 / 收起
              if (wide)
                TweenAnimationBuilder<double>(
                  tween: Tween(end: _panel ? 1 : 0),
                  duration: const Duration(milliseconds: 220),
                  curve: Curves.easeOutCubic,
                  builder: (context, t, child) => t == 0
                      ? const SizedBox.shrink()
                      : ClipRect(
                          child: SizedBox(
                            width: 301 * t,
                            child: OverflowBox(alignment: Alignment.centerLeft, minWidth: 301, maxWidth: 301, child: Opacity(opacity: t, child: child)),
                          ),
                        ),
                  child: Row(children: [
                    VerticalDivider(width: 1, color: c.divider),
                    SizedBox(
                      width: 300,
                      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 12, 8, 4),
                          child: Row(children: [
                            Expanded(child: Text('会话设置', style: TextStyle(fontSize: c.body + 1, fontWeight: FontWeight.w600, color: c.text))),
                            LIconButton(LIcons.close, tooltip: '关闭', onPressed: () => setState(() => _panel = false)),
                          ]),
                        ),
                        Expanded(child: SessionSettingsPanel(ctl: ctl)),
                      ]),
                    ),
                  ]),
                ),
              if (!shell.phone) BrowserSidePanel(total: shell.width),
            ]),
          ),
        ]);
      },
    );
  }
}

/// 新会话空白页：示例提示，点了填入输入框
class NewSessionView extends StatelessWidget {
  final SessionController ctl;
  const NewSessionView({super.key, required this.ctl});

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    final withWorker = ctl.workers.isNotEmpty;
    final (greeting, agentExamples) = agentGreeting(ctl);
    final examples = agentExamples.isNotEmpty
        ? agentExamples
        : withWorker
        ? const ['看看这台电脑的磁盘空间', '截个屏告诉我屏幕上有什么', '整理下载文件夹']
        : const ['用通俗的话解释一下什么是 TLS 证书指纹', '帮我写一封简短的请假邮件', '用 Python 写一个批量重命名文件的脚本'];
    return LayoutBuilder(
      builder: (context, cons) => SingleChildScrollView(
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: cons.maxHeight),
          child: Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 440),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  AgentPickerRow(ctl: ctl),
                  if (Scope.of<AppState>(context).agents.isNotEmpty) const SizedBox(height: 18),
                  const Mascot(size: 80),
                  const SizedBox(height: 14),
                  Text(greeting ?? (withWorker ? '让 Worker 帮你做点什么' : '有什么可以帮你？'), textAlign: TextAlign.center, style: TextStyle(fontSize: c.title + 2, fontWeight: FontWeight.w600, color: c.text)),
                  const SizedBox(height: 22),
                  for (final e in examples)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Pressable(
                        onTap: () {
                          ctl.input.text = e;
                          ctl.input.selection = TextSelection.collapsed(offset: e.length);
                        },
                        builder: (context, hovered, pressed) => Container(
                          padding: EdgeInsets.symmetric(horizontal: 14, vertical: c.desktop ? 10 : 12),
                          decoration: BoxDecoration(
                            color: hovered || pressed ? c.hover : c.bg2,
                            borderRadius: BorderRadius.circular(LimonRadius.card),
                            border: Border.all(color: c.divider),
                          ),
                          child: Row(children: [
                            Expanded(child: Text(e, style: TextStyle(fontSize: c.body, color: c.text))),
                            const SizedBox(width: 8),
                            Transform.rotate(angle: 0.785, child: Icon(LIcons.send, size: 14, color: c.text2)),
                          ]),
                        ),
                      ),
                    ),
                  const SizedBox(height: 10),
                  IncognitoSwitch(ctl: ctl),
                ]),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
