/// 交互组件（docs/ui-components.md）共用：本地查看状态、作答、颜色与图标名、数字格式、按钮、勾选标记、输入框。
library;

import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/client.dart';
import '../../models/models.dart';
import '../../state/session_controller.dart';
import '../../ui/widgets.dart';

/// 组件的本地查看状态：整个会话期间按组件 ID 保留（消息被替换、滚出屏幕再回来都不丢）。
class UiView extends ChangeNotifier {
  bool pending = false;
  String error = '';

  // 选择题、表单
  List<String> sel = [];
  bool otherOn = false;
  final TextEditingController other = TextEditingController();
  final Map<String, dynamic> values = {};
  final Map<String, TextEditingController> inputs = {};
  Map<String, String> errors = {};
  bool tried = false;
  bool inited = false;

  /// 清单勾上的序号
  List<int>? done;

  // 表格
  String sortKey = '';
  int sortDir = 0;
  final TextEditingController filter = TextEditingController();
  int page = 0;
  List<int> rows = [];

  // 图表：隐藏的系列 / 扇区
  List<int> hidden = [];

  // 日历
  String cursor = '';
  Map<String, dynamic>? calSel;
  String dayOpen = '';

  /// 进度条上次的百分比（原位过渡）
  final Map<int, double> lastPct = {};

  TextEditingController input(String name, String initial) => inputs.putIfAbsent(name, () => TextEditingController(text: initial));

  void changed() => notifyListeners();
}

final _views = Expando<Map<String, UiView>>();

/// 会话里某个组件的查看状态
UiView uiViewOf(SessionController ctl, String id) => (_views[ctl] ??= {}).putIfAbsent(id, UiView.new);

/// 作答：`POST /api/sessions/{sid}/ui/{id}/answer {value}`。成功后等服务器推来带 `answer` 的组件消息；失败时恢复可操作并显示原因。
Future<void> answerUi(SessionController ctl, String id, Object value) async {
  final v = uiViewOf(ctl, id);
  final c = ctl.app.client, sid = ctl.sessionId;
  if (c == null || sid == null) {
    v.error = '未连接服务器';
    v.changed();
    return;
  }
  v.pending = true;
  v.error = '';
  v.changed();
  try {
    await c.post('/api/sessions/$sid/ui/$id/answer', {'value': value});
  } on LimonError catch (e) {
    v.pending = false;
    v.error = e.message.isEmpty ? '提交失败，请重试' : e.message;
    v.changed();
  }
}

/// 交给各组件的上下文
class UiCtx {
  final Json ui;
  final Json c;
  final UiView view;
  final bool compact;
  final bool answered;
  final bool interactive;
  final void Function(Object value) submit;

  /// 附件图片的范围（同一条消息）
  final String scope;

  const UiCtx({required this.ui, required this.c, required this.view, required this.compact, required this.answered, required this.interactive, required this.submit, required this.scope});

  /// 可以操作：交互组件、未作答、不在提交中
  bool get live => interactive && !answered && !view.pending;
  Json get answer => jMap(ui['answer']);
  String get id => jStr(ui['id']);
  void refresh() => view.changed();
}

/// 默认可交互的组件；其余按组件内容判断（有按钮、select、interactive）
bool uiInteractive(Json ui) {
  final v = ui['interactive'];
  if (v is bool) return v;
  final c = jMap(ui['component']);
  switch (jStr(c['type'])) {
    case 'choice' || 'form' || 'confirm':
      return true;
    case 'card':
      return c['buttons'] is List && (c['buttons'] as List).isNotEmpty;
    case 'cards':
      return c['cards'] is List && (c['cards'] as List).any((x) => x is Map && x['buttons'] is List && (x['buttons'] as List).isNotEmpty);
    case 'checklist':
      return jBool(c['interactive']);
    case 'table' || 'calendar':
      final s = jStr(c['select'], 'none');
      return s.isNotEmpty && s != 'none';
  }
  return false;
}

bool uiAnswered(Json ui) => ui['answer'] != null || jInt(ui['answered_at']) > 0;

// ---------------- 小工具 ----------------

List<Json> arrOf(Object? v) => v is List
    ? [
        for (final e in v)
          if (e is Map) e.cast<String, dynamic>(),
      ]
    : const [];

List<Object?> listOf(Object? v) => v is List ? v : const [];

double? numOf(Object? v) {
  if (v is num && v.isFinite) return v.toDouble();
  if (v is String && v.trim().isNotEmpty) return double.tryParse(v.trim());
  return null;
}

/// 数字显示：千分位，最多两位小数（小于 1 的最多四位）
String fmtNum(num v, {int? digits}) {
  if (!v.isFinite) return '';
  final a = v.abs();
  final d =
      digits ??
      (a >= 1000
          ? 0
          : a >= 1
          ? 2
          : 4);
  var s = v.toStringAsFixed(d);
  if (s.contains('.')) s = s.replaceFirst(RegExp(r'\.?0+$'), '');
  if (s == '-0') s = '0';
  final neg = s.startsWith('-');
  if (neg) s = s.substring(1);
  final parts = s.split('.');
  final ip = parts[0].replaceAllMapped(RegExp(r'\B(?=(\d{3})+(?!\d))'), (_) => ',');
  return '${neg ? '-' : ''}$ip${parts.length > 1 ? '.${parts[1]}' : ''}';
}

/// 大数字缩写：1.2万、3.4亿
String shortNum(num v) {
  final a = v.abs();
  String trim(double x) => x.toStringAsFixed(2).replaceFirst(RegExp(r'\.?0+$'), '');
  if (a >= 1e8) return '${trim(v / 1e8)}亿';
  if (a >= 1e4) return '${trim(v / 1e4)}万';
  return fmtNum(v);
}

bool isHttpUrl(Object? u) => u is String && RegExp(r'^https?://', caseSensitive: false).hasMatch(u);

/// docs/platform.md 1.1 的颜色表
const uiColors = <String, Color>{
  'lemon': Color(0xFFE0C200),
  'green': Color(0xFF3DB83A),
  'teal': Color(0xFF14A3A3),
  'blue': Color(0xFF2A62D6),
  'indigo': Color(0xFF5B5BD6),
  'purple': Color(0xFF9B51E0),
  'pink': Color(0xFFE5488A),
  'red': Color(0xFFE5484D),
  'orange': Color(0xFFF08C00),
  'gray': Color(0xFF6B7280),
};

/// 图表与多组数据默认的配色顺序
const uiPalette = ['blue', 'teal', 'orange', 'purple', 'pink', 'green', 'indigo', 'red', 'lemon', 'gray'];

Color uiColor(Object? name, [String fallback = 'lemon']) => uiColors[name] ?? uiColors[fallback] ?? uiColors['lemon']!;

/// 彩色图标、标签在深色下提亮一点
Color uiFg(LimonColors c, Color col) => c.dark ? Color.lerp(col, Colors.white, 0.35)! : col;

/// 彩色的浅底（color-mix(col 14%, bg)）
Color uiTint(LimonColors c, Color col, double k) => Color.alphaBlend(col.withValues(alpha: c.dark ? math.min(1, k * 1.6) : k), c.bg);

/// 组件里用到的 Lucide 图标名（与旧渲染器的内置表一致，不认识的不显示）
const uiIcons = <String, IconData>{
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
  'check': LucideIcons.check,
  'x': LucideIcons.x,
  'plus': LucideIcons.plus,
  'minus': LucideIcons.minus,
  'chevron-left': LucideIcons.chevronLeft,
  'chevron-right': LucideIcons.chevronRight,
  'chevron-down': LucideIcons.chevronDown,
  'arrow-up': LucideIcons.arrowUp,
  'arrow-down': LucideIcons.arrowDown,
  'arrow-right': LucideIcons.arrowRight,
  'chevrons-up-down': LucideIcons.chevronsUpDown,
  'trending-up': LucideIcons.trendingUp,
  'trending-down': LucideIcons.trendingDown,
  'info': LucideIcons.info,
  'circle-check': LucideIcons.circleCheck,
  'circle-x': LucideIcons.circleX,
  'circle-alert': LucideIcons.circleAlert,
  'triangle-alert': LucideIcons.triangleAlert,
  'circle': LucideIcons.circle,
  'map-pin': LucideIcons.mapPin,
  'external-link': LucideIcons.externalLink,
  'link': LucideIcons.link,
  'mouse-pointer-click': LucideIcons.mousePointerClick,
  'home': LucideIcons.house,
  'bell': LucideIcons.bell,
  'users': LucideIcons.users,
  'phone': LucideIcons.phone,
  'plane': LucideIcons.plane,
  'package': LucideIcons.package,
  'zap': LucideIcons.zap,
  'download': LucideIcons.download,
  'upload': LucideIcons.upload,
  'tag': LucideIcons.tag,
  'gift': LucideIcons.gift,
  'wallet': LucideIcons.wallet,
  'credit-card': LucideIcons.creditCard,
  'building': LucideIcons.building,
  'car': LucideIcons.car,
  'thumbs-up': LucideIcons.thumbsUp,
  'settings': LucideIcons.settings,
  'layout-grid': LucideIcons.layoutGrid,
  'list': LucideIcons.list,
  'skip-forward': LucideIcons.skipForward,
  'ban': LucideIcons.ban,
};

IconData? uiIcon(Object? name) => name is String ? uiIcons[name] : null;

// ---------------- 控件 ----------------

enum UiBtnKind { primary, secondary, danger }

/// 组件里的按钮：主按钮柠檬黄、危险红底白字；作答后所选的加描边，其余变淡
class UiButton extends StatelessWidget {
  final String label;
  final UiBtnKind kind;
  final VoidCallback? onTap;
  final bool pending;
  final bool chosen;
  final bool faded;
  final IconData? icon;
  const UiButton(this.label, {super.key, this.kind = UiBtnKind.secondary, this.onTap, this.pending = false, this.chosen = false, this.faded = false, this.icon});

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    final (bg, fg, border) = switch (kind) {
      UiBtnKind.primary => (c.primary, c.onPrimary, Colors.transparent),
      UiBtnKind.danger => (c.danger, Colors.white, Colors.transparent),
      UiBtnKind.secondary => (c.bg, c.text, c.divider),
    };
    final enabled = onTap != null && !pending;
    final opacity = faded ? 0.4 : (!enabled && !chosen && !pending ? 0.55 : 1.0);
    return Opacity(
      opacity: opacity,
      child: Pressable(
        onTap: enabled ? onTap : null,
        builder: (context, hovered, pressed) => Container(
          height: c.desktop ? 32 : 36,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          decoration: BoxDecoration(
            color: hovered ? (kind == UiBtnKind.secondary ? c.bg2 : Color.alphaBlend(Colors.black.withValues(alpha: 0.1), bg)) : bg,
            borderRadius: BorderRadius.circular(LimonRadius.control),
            border: Border.all(color: border),
            boxShadow: chosen ? [BoxShadow(color: c.accent.withValues(alpha: 0.55), spreadRadius: 2)] : null,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (pending) ...[
                LSpinner(size: 13, color: fg),
                const SizedBox(width: 6),
              ] else if (chosen) ...[
                Icon(LucideIcons.check, size: 14, color: fg),
                const SizedBox(width: 5),
              ] else if (icon != null) ...[
                Icon(icon, size: 14, color: fg),
                const SizedBox(width: 5),
              ],
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 14, color: fg, fontWeight: kind == UiBtnKind.secondary ? FontWeight.w400 : FontWeight.w600),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 勾选标记：方框（多选、清单）/ 圆点（单选）；[some] 为部分选中
class OptMark extends StatelessWidget {
  final bool on;
  final bool radio;
  final bool some;

  /// 已完成（静态清单）：绿色
  final bool green;
  const OptMark(this.on, {super.key, this.radio = false, this.some = false, this.green = false});

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    final filled = on || some;
    final fill = green ? c.success : c.primary;
    return Container(
      width: 18,
      height: 18,
      decoration: BoxDecoration(
        color: filled ? fill : c.bg,
        shape: radio ? BoxShape.circle : BoxShape.rectangle,
        borderRadius: radio ? null : BorderRadius.circular(5),
        border: Border.all(color: filled ? (green ? fill : (c.dark ? fill : c.accent)) : c.text2.withValues(alpha: 0.7), width: 1.5),
      ),
      child: filled ? Icon(some ? LucideIcons.minus : LucideIcons.check, size: 12, color: green ? Colors.white : c.onPrimary, weight: 700) : null,
    );
  }
}

/// 组件里的输入框（白底、圆角 10、聚焦强调色描边、出错红框）
class UiInput extends StatefulWidget {
  final TextEditingController controller;
  final String? placeholder;
  final bool enabled;
  final bool invalid;
  final int maxLines;
  final int minLines;
  final TextInputType? keyboardType;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;
  final Widget? prefix;
  final Widget? suffix;
  final List<TextInputFormatter>? formatters;
  final FocusNode? focusNode;
  final bool autofocus;
  const UiInput({
    super.key,
    required this.controller,
    this.placeholder,
    this.enabled = true,
    this.invalid = false,
    this.maxLines = 1,
    this.minLines = 1,
    this.keyboardType,
    this.onChanged,
    this.onSubmitted,
    this.prefix,
    this.suffix,
    this.formatters,
    this.focusNode,
    this.autofocus = false,
  });

  @override
  State<UiInput> createState() => _UiInputState();
}

class _UiInputState extends State<UiInput> {
  FocusNode? _own;
  FocusNode get _f => widget.focusNode ?? (_own ??= FocusNode());

  @override
  void initState() {
    super.initState();
    _f.addListener(_changed);
  }

  void _changed() => setState(() {});

  @override
  void dispose() {
    _f.removeListener(_changed);
    _own?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    final focused = _f.hasFocus;
    final border = widget.invalid ? c.danger : (focused ? c.accent : c.divider);
    return Container(
      constraints: const BoxConstraints(minHeight: 36),
      decoration: BoxDecoration(
        color: widget.enabled ? c.bg : c.bg2,
        borderRadius: BorderRadius.circular(LimonRadius.control),
        border: Border.all(color: border, width: focused || widget.invalid ? 1.5 : 1),
      ),
      padding: EdgeInsets.only(left: widget.prefix == null ? 10 : 6, right: widget.suffix == null ? 10 : 2),
      child: Row(
        crossAxisAlignment: widget.maxLines > 1 ? CrossAxisAlignment.start : CrossAxisAlignment.center,
        children: [
          if (widget.prefix != null) Padding(padding: const EdgeInsets.only(right: 6), child: widget.prefix!),
          Expanded(
            child: Material(
              type: MaterialType.transparency,
              child: TextField(
                controller: widget.controller,
                focusNode: _f,
                enabled: widget.enabled,
                autofocus: widget.autofocus,
                maxLines: widget.maxLines,
                minLines: widget.minLines,
                keyboardType: widget.keyboardType,
                inputFormatters: widget.formatters,
                onChanged: widget.onChanged,
                onSubmitted: widget.onSubmitted,
                style: TextStyle(fontSize: 14, color: c.text, height: 1.4),
                cursorColor: c.accent,
                decoration: InputDecoration(
                  isDense: true,
                  border: InputBorder.none,
                  contentPadding: const EdgeInsets.symmetric(vertical: 8),
                  hintText: widget.placeholder,
                  hintStyle: TextStyle(fontSize: 14, color: c.text2.withValues(alpha: 0.8)),
                ),
              ),
            ),
          ),
          if (widget.suffix != null) widget.suffix!,
        ],
      ),
    );
  }
}

/// 灰色小字提示（底部左侧）
class UiHint extends StatelessWidget {
  final String text;
  const UiHint(this.text, {super.key});

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    return Text(text, style: TextStyle(fontSize: 12, color: c.text2));
  }
}

/// 组件底部一行：左侧提示，右侧按钮
class UiFoot extends StatelessWidget {
  final String? hint;
  final List<Widget> children;
  const UiFoot({super.key, this.hint, required this.children});

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 12),
    child: Row(
      children: [
        Expanded(child: hint == null || hint!.isEmpty ? const SizedBox.shrink() : UiHint(hint!)),
        Wrap(spacing: 8, runSpacing: 8, alignment: WrapAlignment.end, children: children),
      ],
    ),
  );
}
