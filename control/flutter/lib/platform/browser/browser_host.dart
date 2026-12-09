/// 内置浏览器的常驻宿主：建 [BrowserController]、接上事件流与设置，把各标签页的 WebView 放在应用最上层。
/// 浏览器面板 / 浏览器页里只放一个占位 [BrowserSlot]，它报告自己在窗口里的位置，WebView 就摆到那里；
/// 没有占位在显示（面板关着、切到别的页面、上面盖了弹窗）时 WebView 停在窗口外面继续运行，AI 照样能操作。
/// Linux 没有平台视图：WebView 是叠在 Flutter 窗口上的 GTK 控件，由 [LinuxWebLayer] 按同样的位置摆放（linux_tab.dart）。
library;

import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart' show WebViewEnvironment;
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../pages/settings_page.dart' show SettingsHooks;
import '../../state/app_state.dart';
import 'browser_controller.dart';
import 'linux_tab.dart';
import 'webview_tab.dart';

class BrowserHost extends StatefulWidget {
  final AppState app;
  final Widget child;
  const BrowserHost({super.key, required this.app, required this.child});

  @override
  State<BrowserHost> createState() => _BrowserHostState();
}

class _BrowserHostState extends State<BrowserHost> {
  late final BrowserController ctl;
  String? _script;
  WebViewEnvironment? _env;
  LinuxWebLayer? _linux;

  AppState get app => widget.app;

  @override
  void initState() {
    super.initState();
    final supported = webViewSupported;
    final linux = !kIsWeb && Platform.isLinux;
    ctl = BrowserController(
      app: app,
      supported: supported,
      createTab: (c, {windowId}) => linux ? LinuxWebTab(c, windowId: windowId) : WebTab(c, windowId: windowId),
      clearPlatformData: !supported ? null : (linux ? clearLinuxWebData : clearWebViewData),
      openExternal: (u) {
        final uri = Uri.tryParse(u);
        if (uri != null) launchUrl(uri, mode: LaunchMode.externalApplication);
      },
    );
    BrowserController.instance = ctl;
    app.eventTaps.add(ctl.handleEvent);
    app.connectedTaps.add(_report);
    SettingsHooks.browserSupported = supported;
    SettingsHooks.browserEnabledChanged = ctl.setEnabled;
    SettingsHooks.clearBrowserData = supported ? ctl.clearData : null;
    if (supported && linux) {
      _linux = LinuxWebLayer(ctl);
    } else if (supported) {
      Future.wait([agentScript, webViewEnvironment]).then((v) {
        if (!mounted) return;
        setState(() {
          _script = v[0] as String;
          _env = v[1] as WebViewEnvironment?;
        });
      });
    }
  }

  void _report() => ctl.report();

  @override
  void dispose() {
    app.eventTaps.remove(ctl.handleEvent);
    app.connectedTaps.remove(_report);
    if (identical(SettingsHooks.browserEnabledChanged, ctl.setEnabled)) {
      SettingsHooks.browserEnabledChanged = null;
      SettingsHooks.clearBrowserData = null;
    }
    _linux?.dispose();
    ctl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final script = _script;
    return Stack(fit: StackFit.expand, children: [
      widget.child,
      if (script != null)
        ListenableBuilder(
          listenable: ctl,
          builder: (context, _) {
            if (ctl.tabs.isEmpty) return const SizedBox.shrink();
            final r = ctl.slotRect;
            final size = r?.size ?? ctl.parkedSize;
            final views = IndexedStack(
              index: ctl.current.clamp(0, ctl.tabs.length - 1),
              sizing: StackFit.expand,
              children: [
                for (final t in ctl.tabs)
                  KeyedSubtree(key: ValueKey(t.id), child: WebTabView(tab: t as WebTab, script: script, environment: _env)),
              ],
            );
            // 停放（没有占位在显示）：窗口左边外面，保持大小继续渲染（截图、脚本都照常）。
            // 两种情况的控件结构必须一样，否则 WebView 会被重建。
            return Positioned(
              left: r?.left ?? -size.width - 64,
              top: r?.top ?? 0,
              width: size.width,
              height: size.height,
              child: IgnorePointer(ignoring: r == null, child: views),
            );
          },
        ),
    ]);
  }
}

/// 网页显示区的占位：报告自己在窗口里的位置（所在页面不是最上层时报告不显示）
class BrowserSlot extends StatelessWidget {
  final BrowserController controller;
  const BrowserSlot({super.key, required this.controller});

  @override
  Widget build(BuildContext context) {
    final route = ModalRoute.of(context);
    final visible = (route?.isCurrent ?? true) && TickerMode.valuesOf(context).enabled;
    return _Slot(controller: controller, visible: visible);
  }
}

class _Slot extends LeafRenderObjectWidget {
  final BrowserController controller;
  final bool visible;
  const _Slot({required this.controller, required this.visible});

  @override
  RenderObject createRenderObject(BuildContext context) => _SlotBox(controller, visible);

  @override
  void updateRenderObject(BuildContext context, _SlotBox r) {
    r.controller = controller;
    r.visible = visible;
  }
}

class _SlotBox extends RenderBox {
  BrowserController controller;
  bool _visible;
  _SlotBox(this.controller, this._visible);

  set visible(bool v) {
    if (v == _visible) return;
    _visible = v;
    _report();
  }

  bool _watching = false;

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _watching = true;
    _tick();
  }

  /// 每一帧画完后核对一次位置（祖先平移、缓存的图层不会让这里重画）
  void _tick() {
    if (!_watching) return;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _report();
      _tick();
    });
  }

  void _report() {
    if (!attached || !hasSize) return;
    if (!_visible || size.isEmpty) {
      controller.reportSlot(this, null);
      return;
    }
    controller.reportSlot(this, localToGlobal(Offset.zero) & size);
  }

  @override
  bool get sizedByParent => true;

  @override
  Size computeDryLayout(BoxConstraints constraints) => constraints.biggest;

  @override
  void paint(PaintingContext context, Offset offset) {}

  @override
  void detach() {
    _watching = false;
    controller.reportSlot(this, null);
    super.detach();
  }

  @override
  bool hitTestSelf(Offset position) => true;
}
