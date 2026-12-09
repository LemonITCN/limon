/// 内置浏览器界面（docs/browser.md 2）：工具栏（后退、前进、刷新、地址栏、新标签页、关闭）、标签条、
/// 「AI 正在操作」条（停止 / 接管 / 交还）、网站授权条、网页弹窗条、网页区（[BrowserSlot]）。
/// 宽屏是会话右侧可拖宽度的面板，手机是全屏页；手机对话页顶部有「AI 正在使用浏览器」提示。
library;

import 'package:material_ui/material_ui.dart';

import '../../state/app_state.dart';
import '../../state/scope.dart';
import '../../ui/adaptive_shell.dart' show phoneRoute;
import '../../ui/widgets.dart';
import 'browser_controller.dart';
import 'browser_host.dart';
import 'browser_logic.dart';

/// 会话页顶栏的「浏览器」按钮：宽屏开合右侧面板，手机进全屏浏览器页。没有内置浏览器时不显示。
class BrowserTopButton extends StatelessWidget {
  final bool phone;
  const BrowserTopButton({super.key, required this.phone});

  @override
  Widget build(BuildContext context) {
    final b = BrowserController.instance;
    if (b == null || !b.supported) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: b,
      builder: (context, _) {
        if (!b.enabled) return const SizedBox.shrink();
        return LIconButton(
          LIcons.globe,
          tooltip: '浏览器',
          selected: !phone && b.panelOpen,
          onPressed: () {
            if (phone) {
              openBrowserPage(context);
            } else if (b.panelOpen) {
              b.closePanel();
            } else {
              b.openPanel();
            }
          },
        );
      },
    );
  }
}

/// 手机：全屏浏览器页
Future<void> openBrowserPage(BuildContext context) async {
  final b = BrowserController.instance;
  if (b == null) return;
  b.ensureTab();
  await Navigator.of(context, rootNavigator: true).push(phoneRoute((_) => BrowserPage(controller: b)));
}

class BrowserPage extends StatefulWidget {
  final BrowserController controller;
  const BrowserPage({super.key, required this.controller});

  @override
  State<BrowserPage> createState() => _BrowserPageState();
}

class _BrowserPageState extends State<BrowserPage> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => widget.controller.setPageOpen(true));
  }

  @override
  void dispose() {
    final c = widget.controller;
    WidgetsBinding.instance.addPostFrameCallback((_) => c.setPageOpen(false));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final top = MediaQuery.paddingOf(context).top;
    return Padding(
      padding: EdgeInsets.only(top: top),
      child: BrowserPanel(controller: widget.controller, onClose: () => Navigator.of(context).maybePop(), closeIcon: LIcons.chevronDown, closeTooltip: '收起'),
    );
  }
}

/// 宽屏：会话右侧的浏览器面板（开着时），左边缘可拖动调宽度。[total] 是会话区总宽。
class BrowserSidePanel extends StatefulWidget {
  final double total;
  const BrowserSidePanel({super.key, required this.total});

  @override
  State<BrowserSidePanel> createState() => _BrowserSidePanelState();
}

class _BrowserSidePanelState extends State<BrowserSidePanel> {
  static const _key = 'browser_panel_width';
  double? _width;
  double? _dragStart;
  double _dragDx = 0;

  double _clamp(double v) {
    final maxW = (widget.total - 380).clamp(340.0, double.infinity);
    return v.clamp(340.0, maxW);
  }

  @override
  Widget build(BuildContext context) {
    final b = BrowserController.instance;
    if (b == null || !b.supported) return const SizedBox.shrink();
    final app = Scope.read<AppState>(context);
    return ListenableBuilder(
      listenable: b,
      builder: (context, _) {
        if (!b.enabled || !b.panelOpen) return const SizedBox.shrink();
        final c = context.lc;
        _width ??= double.tryParse(app.prefs.store.getString(_key) ?? '') ?? 520;
        final w = _clamp(_width!);
        return Row(mainAxisSize: MainAxisSize.min, children: [
          MouseRegion(
            cursor: SystemMouseCursors.resizeLeftRight,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onHorizontalDragStart: (_) {
                _dragStart = w;
                _dragDx = 0;
              },
              onHorizontalDragUpdate: (d) {
                _dragDx += d.delta.dx;
                setState(() => _width = _clamp((_dragStart ?? w) - _dragDx));
              },
              onHorizontalDragEnd: (_) {
                _dragStart = null;
                app.prefs.store.setString(_key, (_width ?? w).round().toString());
              },
              child: SizedBox(width: 5, child: Center(child: VerticalDivider(width: 1, color: c.divider))),
            ),
          ),
          SizedBox(width: w, child: BrowserPanel(controller: b, onClose: b.closePanel)),
        ]);
      },
    );
  }
}

/// 手机对话页顶部：「AI 正在使用浏览器」，点开浏览器页
class BrowserAiTip extends StatelessWidget {
  const BrowserAiTip({super.key});

  @override
  Widget build(BuildContext context) {
    final b = BrowserController.instance;
    if (b == null || !b.supported) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: b,
      builder: (context, _) {
        if (!b.enabled || b.pageOpen || !b.needsAttention) return const SizedBox.shrink();
        final c = context.lc;
        final p = b.prompt;
        final text = p != null ? 'AI 想访问 ${p.site}，需要你允许' : (b.dialog != null ? '网页弹出了${b.dialog!.kindLabel}' : 'AI 正在使用浏览器');
        return Pressable(
          onTap: () => openBrowserPage(context),
          builder: (context, hovered, pressed) => Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
            decoration: BoxDecoration(
              color: LimonPalette.lemon.withValues(alpha: pressed ? 0.24 : 0.16),
              border: Border(bottom: BorderSide(color: c.divider)),
            ),
            child: Row(children: [
              Icon(p != null ? LIcons.shield : LIcons.globe, size: 15, color: c.accent),
              const SizedBox(width: 8),
              Expanded(child: Text(text, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w500, color: c.text))),
              Text('查看', style: TextStyle(fontSize: 13, color: c.text2)),
              Icon(LIcons.chevronRight, size: 15, color: c.text2),
            ]),
          ),
        );
      },
    );
  }
}

/// 浏览器面板本体（侧边面板与全屏页共用）
class BrowserPanel extends StatelessWidget {
  final BrowserController controller;
  final VoidCallback onClose;
  final IconData closeIcon;
  final String closeTooltip;

  /// 测试：网页区换成这个（golden 里没有 WebView）
  final Widget? content;

  const BrowserPanel({super.key, required this.controller, required this.onClose, this.closeIcon = LIcons.close, this.closeTooltip = '关闭浏览器', this.content});

  @override
  Widget build(BuildContext context) {
    final b = controller;
    return ListenableBuilder(
      listenable: b,
      builder: (context, _) {
        final c = context.lc;
        final t = b.currentTab;
        return ColoredBox(
          color: c.bg,
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            _Toolbar(b: b, tab: t, onClose: onClose, closeIcon: closeIcon, closeTooltip: closeTooltip),
            if (b.tabs.length > 1) _TabStrip(b: b),
            Divider(height: 1, color: c.divider),
            _Bars(b: b),
            if (t != null) _Progress(tab: t) else const SizedBox(height: 2),
            Expanded(
              child: !b.enabled
                  ? const EmptyView(icon: LIcons.globe, title: '内置浏览器已关闭')
                  : t == null
                      ? const EmptyView(icon: LIcons.globe, title: '没有打开的网页')
                      : (content ?? BrowserSlot(controller: b)),
            ),
          ]),
        );
      },
    );
  }
}

class _Toolbar extends StatefulWidget {
  final BrowserController b;
  final BrowserTab? tab;
  final VoidCallback onClose;
  final IconData closeIcon;
  final String closeTooltip;
  const _Toolbar({required this.b, required this.tab, required this.onClose, required this.closeIcon, required this.closeTooltip});

  @override
  State<_Toolbar> createState() => _ToolbarState();
}

class _ToolbarState extends State<_Toolbar> {
  final _address = TextEditingController();
  final _focus = FocusNode();
  BrowserTab? _listening;

  @override
  void initState() {
    super.initState();
    _focus.addListener(_sync);
    _listen();
  }

  @override
  void didUpdateWidget(_Toolbar old) {
    super.didUpdateWidget(old);
    _listen();
  }

  void _listen() {
    final t = widget.tab;
    if (identical(t, _listening)) return;
    _listening?.removeListener(_onTab);
    _listening = t;
    t?.addListener(_onTab);
    _sync();
  }

  void _onTab() {
    if (!mounted) return;
    _sync();
    setState(() {});
  }

  void _sync() {
    if (_focus.hasFocus) return;
    final u = widget.tab?.url ?? '';
    final s = u == 'about:blank' ? '' : u;
    if (_address.text != s) _address.text = s;
  }

  @override
  void dispose() {
    _listening?.removeListener(_onTab);
    _focus.dispose();
    _address.dispose();
    super.dispose();
  }

  void _submit(String v) {
    final err = widget.b.userOpen(v);
    if (err != null) Scope.read<AppState>(context).showToast(err);
    _focus.unfocus();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    final b = widget.b;
    final t = widget.tab;
    final secure = (t?.url ?? '').startsWith('https://');
    final enabled = b.enabled;
    return Container(
      height: c.desktop ? 44 : 52,
      padding: const EdgeInsets.symmetric(horizontal: 6),
      child: Row(children: [
        LIconButton(LIcons.chevronLeft, tooltip: '后退', onPressed: t != null && t.canBack ? () => t.goBack() : null),
        LIconButton(LIcons.chevronRight, tooltip: '前进', onPressed: t != null && t.canForward ? () => t.goForward() : null),
        if (t != null && t.loading)
          LIconButton(LIcons.close, tooltip: '停止加载', onPressed: () => t.stopLoading())
        else
          LIconButton(LIcons.refresh, tooltip: '刷新', onPressed: t != null && t.url.isNotEmpty ? () => t.reload() : null),
        const SizedBox(width: 4),
        Expanded(
          child: Container(
            height: c.desktop ? 30 : 36,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            decoration: BoxDecoration(
              color: c.bg2,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: _focus.hasFocus ? c.accent : c.divider),
            ),
            child: Row(children: [
              Icon(secure ? LIcons.lock : LIcons.globe, size: 13, color: c.text2),
              const SizedBox(width: 6),
              Expanded(
                child: TextField(
                  controller: _address,
                  focusNode: _focus,
                  enabled: enabled,
                  keyboardType: TextInputType.url,
                  textInputAction: TextInputAction.go,
                  autocorrect: false,
                  enableSuggestions: false,
                  onSubmitted: _submit,
                  style: TextStyle(fontSize: 13, color: c.text),
                  cursorColor: c.accent,
                  decoration: InputDecoration(
                    isDense: true,
                    border: InputBorder.none,
                    contentPadding: const EdgeInsets.symmetric(vertical: 6),
                    hintText: '输入网址',
                    hintStyle: TextStyle(fontSize: 13, color: c.text2),
                  ),
                ),
              ),
            ]),
          ),
        ),
        const SizedBox(width: 4),
        LIconButton(LIcons.plus, tooltip: '新建标签页', onPressed: enabled && b.tabs.length < BrowserLogic.maxTabs ? () => b.newTab() : null),
        LIconButton(widget.closeIcon, tooltip: widget.closeTooltip, onPressed: widget.onClose),
      ]),
    );
  }
}

class _TabStrip extends StatelessWidget {
  final BrowserController b;
  const _TabStrip({required this.b});

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    return SizedBox(
      height: 34,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(8, 0, 8, 6),
        children: [
          for (var i = 0; i < b.tabs.length; i++)
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: ListenableBuilder(
                listenable: b.tabs[i],
                builder: (context, _) {
                  final t = b.tabs[i];
                  final sel = i == b.current;
                  return Pressable(
                    onTap: () => b.selectTab(i),
                    tooltip: '[${i + 1}] ${t.url.isEmpty ? 'about:blank' : t.url}',
                    builder: (context, hovered, pressed) => Container(
                      height: 28,
                      padding: const EdgeInsets.only(left: 10, right: 2),
                      decoration: BoxDecoration(
                        color: sel ? c.bg2 : (hovered ? c.hover : Colors.transparent),
                        borderRadius: BorderRadius.circular(7),
                        border: Border.all(color: sel ? c.divider : Colors.transparent),
                      ),
                      child: Row(mainAxisSize: MainAxisSize.min, children: [
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 140),
                          child: Text(t.displayTitle, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, fontWeight: sel ? FontWeight.w600 : FontWeight.w400, color: sel ? c.text : c.text2)),
                        ),
                        LIconButton(LIcons.close, tooltip: '关闭标签页', size: 11, box: 20, onPressed: () => b.closeTab(i)),
                      ]),
                    ),
                  );
                },
              ),
            ),
        ],
      ),
    );
  }
}

class _Progress extends StatelessWidget {
  final BrowserTab tab;
  const _Progress({required this.tab});

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    return ListenableBuilder(
      listenable: tab,
      builder: (context, _) => SizedBox(
        height: 2,
        child: tab.loading
            ? Align(
                alignment: Alignment.centerLeft,
                child: FractionallySizedBox(widthFactor: tab.progress.clamp(0.05, 1.0), child: ColoredBox(color: c.accent, child: const SizedBox.expand())),
              )
            : null,
      ),
    );
  }
}

/// AI 操作条、授权条、弹窗条
class _Bars extends StatefulWidget {
  final BrowserController b;
  const _Bars({required this.b});

  @override
  State<_Bars> createState() => _BarsState();
}

class _BarsState extends State<_Bars> {
  final _prompt = TextEditingController();
  int? _dialogId;

  @override
  void dispose() {
    _prompt.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    final b = widget.b;
    final a = b.active;
    final p = b.prompt;
    final d = b.dialog;
    if (d != null && d.id != _dialogId) {
      _dialogId = d.id;
      _prompt.text = d.defaultValue;
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (b.takeover)
        _bar(context, icon: LIcons.user, tint: c.text2, text: '你正在操作浏览器，AI 已暂停', buttons: [
          _BarButton('交还', primary: true, onTap: b.handBack),
        ])
      else if (a != null)
        _bar(context, icon: LIcons.bot, tint: c.accent, text: 'AI 正在操作：${a.label}', buttons: [
          _BarButton('停止', onTap: b.stopAi),
          _BarButton('接管', onTap: b.takeOver),
        ]),
      if (p != null)
        Container(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
          decoration: BoxDecoration(color: c.warning.withValues(alpha: 0.12), border: Border(bottom: BorderSide(color: c.divider))),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Icon(LIcons.shield, size: 16, color: c.warning),
              const SizedBox(width: 8),
              Expanded(
                child: Text.rich(
                  TextSpan(children: [
                    const TextSpan(text: 'Limon 想访问 '),
                    TextSpan(text: p.site, style: const TextStyle(fontWeight: FontWeight.w600)),
                  ]),
                  style: TextStyle(fontSize: c.body, color: c.text),
                ),
              ),
            ]),
            const SizedBox(height: 8),
            Wrap(spacing: 8, runSpacing: 6, children: [
              _BarButton('仅这次', onTap: () => b.answerPrompt(Grant.once)),
              _BarButton('本会话', onTap: () => b.answerPrompt(Grant.session)),
              _BarButton('一直允许', primary: true, onTap: () => b.answerPrompt(Grant.always)),
              _BarButton('拒绝', danger: true, onTap: () => b.answerPrompt(Grant.deny)),
            ]),
          ]),
        ),
      if (d != null)
        Container(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
          decoration: BoxDecoration(color: c.bg2, border: Border(bottom: BorderSide(color: c.divider))),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Padding(padding: const EdgeInsets.only(top: 1), child: Icon(LIcons.alert, size: 16, color: c.text2)),
              const SizedBox(width: 8),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('网页${d.kindLabel}', style: TextStyle(fontSize: c.small, color: c.text2)),
                  const SizedBox(height: 2),
                  Text(d.message.isEmpty ? ' ' : d.message, maxLines: 6, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: c.body, color: c.text)),
                ]),
              ),
            ]),
            if (d.kind == 'prompt') ...[
              const SizedBox(height: 8),
              LTextField(controller: _prompt, onSubmitted: (v) => b.answerDialog(true, v)),
            ],
            const SizedBox(height: 8),
            Row(mainAxisAlignment: MainAxisAlignment.end, children: [
              if (d.kind != 'alert') ...[_BarButton('取消', onTap: () => b.answerDialog(false)), const SizedBox(width: 8)],
              _BarButton('确定', primary: true, onTap: () => b.answerDialog(true, _prompt.text)),
            ]),
          ]),
        ),
    ]);
  }

  Widget _bar(BuildContext context, {required IconData icon, required Color tint, required String text, required List<Widget> buttons}) {
    final c = context.lc;
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 7, 12, 7),
      decoration: BoxDecoration(color: LimonPalette.lemon.withValues(alpha: 0.16), border: Border(bottom: BorderSide(color: c.divider))),
      child: Row(children: [
        Icon(icon, size: 15, color: tint),
        const SizedBox(width: 8),
        Expanded(child: Text(text, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w500, color: c.text))),
        const SizedBox(width: 4),
        for (final w in buttons) Padding(padding: const EdgeInsets.only(left: 6), child: w),
      ]),
    );
  }
}

class _BarButton extends StatelessWidget {
  final String label;
  final VoidCallback onTap;
  final bool primary;
  final bool danger;
  const _BarButton(this.label, {required this.onTap, this.primary = false, this.danger = false});

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    return Pressable(
      onTap: onTap,
      builder: (context, hovered, pressed) => Container(
        height: 26,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
          color: primary ? (hovered || pressed ? Color.alphaBlend(Colors.black.withValues(alpha: 0.06), c.primary) : c.primary) : (hovered || pressed ? c.hover : c.bg),
          borderRadius: BorderRadius.circular(7),
          border: primary ? null : Border.all(color: c.divider),
        ),
        child: Center(
          widthFactor: 1,
          child: Text(label, style: TextStyle(fontSize: 13, fontWeight: primary ? FontWeight.w600 : FontWeight.w500, color: primary ? c.onPrimary : (danger ? c.danger : c.text))),
        ),
      ),
    );
  }
}
