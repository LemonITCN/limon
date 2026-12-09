/// show_ui 交互组件的外框：标题、徽标、内容、「已作答」/ 出错行；本地查看状态按组件 ID 保留。
library;

import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';

import '../../models/models.dart';
import '../../state/session_controller.dart';
import '../../ui/widgets.dart';
import 'ui_basic.dart';
import 'ui_calendar.dart';
import 'ui_chart.dart';
import 'ui_common.dart';
import 'ui_table.dart';

typedef _Kind = Widget Function(BuildContext context, UiCtx k);

const Map<String, _Kind> _kinds = {
  'choice': uiChoice,
  'form': uiForm,
  'confirm': uiConfirm,
  'card': uiCard,
  'cards': uiCards,
  'stats': uiStats,
  'kv': uiKv,
  'callout': uiCallout,
  'progress': uiProgress,
  'steps': uiSteps,
  'checklist': uiChecklist,
  'timeline': uiTimeline,
  'table': uiTable,
  'chart': uiChart,
  'calendar': uiCalendar,
};

/// 消息里的一个交互组件（[ui] 是工具结果的 `ui` 字段）
class UiComponentView extends StatelessWidget {
  final Json ui;
  final SessionController ctl;
  final String scope;
  const UiComponentView({super.key, required this.ui, required this.ctl, this.scope = ''});

  @override
  Widget build(BuildContext context) {
    final id = jStr(ui['id']);
    final view = uiViewOf(ctl, id);
    // 服务器推来作答结果：结束「提交中」
    if (view.pending && uiAnswered(ui)) {
      view.pending = false;
      view.error = '';
    }
    return ListenableBuilder(listenable: view, builder: (context, _) => _build(context, view));
  }

  Widget _build(BuildContext context, UiView view) {
    final c = context.lc;
    final comp = jMap(ui['component']);
    final type = jStr(comp['type']);
    final compact = MediaQuery.sizeOf(context).width < 600;
    final k = UiCtx(
      ui: ui,
      c: comp,
      view: view,
      compact: compact,
      answered: uiAnswered(ui),
      interactive: uiInteractive(ui),
      scope: scope,
      submit: (value) => answerUi(ctl, jStr(ui['id']), value),
    );
    final kind = _kinds[type];
    final pad = compact ? 12.0 : 14.0;
    if (kind == null) {
      return _box(c, pad, Row(children: [
        Icon(LucideIcons.circleAlert, size: 15, color: c.text2),
        const SizedBox(width: 6),
        Flexible(child: Text('无法显示的组件（${type.isEmpty ? '未知类型' : type}）', style: TextStyle(fontSize: 13, color: c.text2))),
      ]));
    }
    if (type == 'checklist') initChecklist(k);
    final badge = type == 'checklist' ? checklistBadge(k) : '';
    final title = type != 'card' && type != 'callout' ? jStr(comp['title']) : '';
    final boxed = !const ['card', 'cards', 'stats', 'callout'].contains(type);
    Widget? foot;
    if (k.answered && k.interactive) {
      final at = jStr(ui['answer_text']);
      foot = _footLine(c, LucideIcons.circleCheck, c.success, c.text2, '已作答${at.isEmpty ? '' : '：$at'}', boxed);
    } else if (view.error.isNotEmpty) {
      foot = _footLine(c, LucideIcons.circleAlert, c.danger, c.danger, view.error, boxed);
    }
    final body = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (title.isNotEmpty || badge.isNotEmpty)
        Padding(
          padding: EdgeInsets.only(bottom: boxed ? 10 : 8),
          child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
            Expanded(child: Text(title, style: TextStyle(fontSize: c.body * 1.02, fontWeight: FontWeight.w600, height: 1.4, color: c.text))),
            if (badge.isNotEmpty) ...[
              const SizedBox(width: 12),
              Text(badge, style: TextStyle(fontSize: 12, color: c.text2, fontFeatures: const [FontFeature.tabularFigures()])),
            ],
          ]),
        ),
      kind(context, k),
      ?foot,
    ]);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: DefaultTextStyle.merge(style: TextStyle(fontSize: c.body, color: c.text), child: boxed ? _box(c, pad, body) : body),
    );
  }

  Widget _box(LimonColors c, double pad, Widget child) => Container(
        padding: EdgeInsets.all(pad),
        decoration: BoxDecoration(color: c.bg, borderRadius: BorderRadius.circular(LimonRadius.card), border: Border.all(color: c.divider)),
        child: child,
      );

  Widget _footLine(LimonColors c, IconData icon, Color iconColor, Color textColor, String text, bool boxed) => Container(
        margin: const EdgeInsets.only(top: 12),
        padding: EdgeInsets.only(top: boxed ? 10 : 0),
        decoration: BoxDecoration(border: boxed ? Border(top: BorderSide(color: c.divider)) : null),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Padding(padding: const EdgeInsets.only(top: 2), child: Icon(icon, size: 14, color: iconColor)),
          const SizedBox(width: 6),
          Expanded(child: Text(text, style: TextStyle(fontSize: 13, height: 1.45, color: textColor))),
        ]),
      );
}
