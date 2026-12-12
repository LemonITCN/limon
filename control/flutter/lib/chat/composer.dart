/// 输入区（docs/ui.md 3.6）：worker 标签行、附件缩略图条、多行输入框、「+」、模型、档位、发送 / 停止。
library;

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../models/models.dart';
import '../pages/file_browser.dart';
import '../platform/attach_input.dart';
import '../state/app_state.dart';
import '../state/scope.dart';
import '../state/session_controller.dart';
import '../state/storage.dart';
import '../ui/widgets.dart';
import 'message_widgets.dart' show chatMaxWidth;
import 'pickers.dart';

class Composer extends StatefulWidget {
  final SessionController ctl;
  const Composer(this.ctl, {super.key});

  @override
  State<Composer> createState() => _ComposerState();
}

class _ComposerState extends State<Composer> {
  late final FocusNode _focus = FocusNode(onKeyEvent: _onKey);
  String _prev = '';

  SessionController get ctl => widget.ctl;

  @override
  void initState() {
    super.initState();
    _prev = ctl.input.text;
    ctl.input.addListener(_onText);
  }

  @override
  void didUpdateWidget(Composer old) {
    super.didUpdateWidget(old);
    if (old.ctl != widget.ctl) {
      old.ctl.input.removeListener(_onText);
      widget.ctl.input.addListener(_onText);
      _prev = widget.ctl.input.text;
    }
  }

  @override
  void dispose() {
    ctl.input.removeListener(_onText);
    _focus.dispose();
    super.dispose();
  }

  void _onText() {
    final t = ctl.input.text;
    final sel = ctl.input.selection;
    // 刚打了一个 @：弹出 worker 选择，并去掉这个 @
    if (t.length == _prev.length + 1 && sel.isCollapsed && sel.baseOffset > 0 && t[sel.baseOffset - 1] == '@' && Scope.read<AppState>(context).workers.isNotEmpty) {
      final at = sel.baseOffset - 1;
      final before = at == 0 ? '' : t[at - 1];
      if (at == 0 || before == ' ' || before == '\n') {
        _prev = t.substring(0, at) + t.substring(at + 1);
        ctl.input.value = TextEditingValue(text: _prev, selection: TextSelection.collapsed(offset: at));
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) pickWorkers(context, ctl);
        });
        return;
      }
    }
    _prev = t;
    setState(() {});
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent e) {
    // 桌面粘贴：剪贴板里是文件或截图时加附件，否则按文字粘贴
    if (e is KeyDownEvent && e.logicalKey == LogicalKeyboardKey.keyV && isDesktopPlatform) {
      final k = HardwareKeyboard.instance;
      final mod = defaultTargetPlatform == TargetPlatform.macOS ? k.isMetaPressed : k.isControlPressed;
      if (mod && !k.isAltPressed && !k.isShiftPressed) {
        pasteAttachments(ctl).then((done) {
          if (!done) pastePlainText(ctl.input);
        });
        return KeyEventResult.handled;
      }
    }
    if (e is! KeyDownEvent || e.logicalKey != LogicalKeyboardKey.enter && e.logicalKey != LogicalKeyboardKey.numpadEnter) return KeyEventResult.ignored;
    if (!isDesktopPlatform) return KeyEventResult.ignored;
    // 输入法还在组字（回车是确认候选词）
    final v = ctl.input.value;
    if (v.composing.isValid && !v.composing.isCollapsed) return KeyEventResult.ignored;
    final k = HardwareKeyboard.instance;
    final mod = k.isMetaPressed || k.isControlPressed;
    final sendKey = Scope.read<AppState>(context).sendKey;
    if (sendKey == SendKey.enter) {
      // 回车发送（AI 工作中是插话）；Cmd/Ctrl+回车：AI 工作中排队，空闲时照常发送
      if (k.isShiftPressed || k.isAltPressed) return KeyEventResult.ignored;
      ctl.send(queue: mod);
      return KeyEventResult.handled;
    }
    // 设成 Cmd/Ctrl+回车发送：再加 Shift 是排队
    if (!mod) return KeyEventResult.ignored;
    ctl.send(queue: k.isShiftPressed);
    return KeyEventResult.handled;
  }

  String get _modKey => defaultTargetPlatform == TargetPlatform.macOS ? '⌘' : 'Ctrl+';

  /// AI 工作中输入框的提示：电脑说快捷键，手机说点按与长按
  String _busyHint(BuildContext context) {
    if (!isDesktopPlatform) return 'AI 工作中：点发送插话，长按发送可排队';
    final mod = Scope.read<AppState>(context).sendKey == SendKey.enter;
    return mod ? 'AI 工作中：回车插话，$_modKey回车排队' : 'AI 工作中：$_modKey回车插话，$_modKey⇧回车排队';
  }

  String _busySendTip(BuildContext context) => isDesktopPlatform ? '插话（右键可选排队）' : '插话（长按可选排队）';

  /// 长按 / 右键发送：选插话还是排队
  Future<void> _sendMenu(BuildContext bctx) async {
    final v = await showMenuBelow<String>(bctx, [
      const LMenuItem('steer', '插话', icon: LIcons.send),
      const LMenuItem('queue', '完成后再发（排队）', icon: LucideIcons.listEnd),
    ]);
    if (v == 'steer') ctl.send();
    if (v == 'queue') ctl.send(queue: true);
  }

  Future<void> _plus(BuildContext bctx) async {
    final app = Scope.read<AppState>(context);
    // 手机多「相册」「拍照」
    final phone = isPhonePlatform;
    if (app.workers.isEmpty && !phone) return _addFiles();
    final a = await showMenuBelow<String>(bctx, [
      const LMenuItem('upload', '上传文件', icon: LIcons.file),
      if (app.workers.isNotEmpty) const LMenuItem('worker', '引用电脑上的文件', icon: LIcons.folder),
      if (phone) const LMenuItem('album', '相册', icon: LIcons.image),
      if (phone) const LMenuItem('camera', '拍照', icon: LucideIcons.camera),
    ]);
    if (!mounted) return;
    if (a == 'upload') return _addFiles();
    if (a == 'album') return pickFromAlbum(ctl);
    if (a == 'camera') return takePhoto(ctl);
    if (a == 'worker') {
      final refs = await openWorkerFileBrowser(context, preferred: ctl.workers);
      if (refs != null && refs.isNotEmpty) ctl.addRefs(refs);
    }
  }

  Future<void> _addFiles() async {
    try {
      final files = await openFiles();
      for (final f in files) {
        final data = await f.readAsBytes();
        ctl.addFile(f.name, f.mimeType ?? guessMime(f.name), data);
      }
    } catch (e) {
      if (mounted) Scope.read<AppState>(context).showToast('读不了这个文件');
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    final app = Scope.of<AppState>(context);
    return ListenableBuilder(
      listenable: ctl,
      builder: (context, _) {
        final model = app.model(ctl.model);
        final modelName = model?.displayName ?? (ctl.model?.modelId.isNotEmpty == true ? ctl.model!.modelId : (app.chatModels.firstOrNull?.displayName ?? '模型'));
        return Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: chatMaxWidth),
            child: Padding(
              padding: EdgeInsets.fromLTRB(12, 4, 12, c.desktop ? 12 : 8),
              // 外框是浅灰底，上面一排（worker）和下面一排（模型、档位、发送）落在外框上；
              // 中间输入区是一块白底（深色下更深）的内框，聚焦时描边加深：三块一眼分得清
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 160),
                decoration: BoxDecoration(
                  color: c.dark ? c.bg2 : c.bg2,
                  borderRadius: BorderRadius.circular(LimonRadius.bubble + 2),
                  border: Border.all(color: c.divider),
                  boxShadow: c.dark ? null : [BoxShadow(color: Colors.black.withValues(alpha: _focus.hasFocus ? 0.07 : 0.04), blurRadius: 14, offset: const Offset(0, 3))],
                ),
                padding: const EdgeInsets.fromLTRB(6, 6, 6, 5),
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
                  Padding(padding: const EdgeInsets.fromLTRB(2, 0, 2, 6), child: _WorkerRow(ctl: ctl)),
                  AnimatedContainer(
                    duration: const Duration(milliseconds: 160),
                    decoration: BoxDecoration(
                      color: c.dark ? c.bg : c.bg,
                      borderRadius: BorderRadius.circular(LimonRadius.bubble - 2),
                      border: Border.all(color: _focus.hasFocus ? c.text2.withValues(alpha: 0.45) : c.divider),
                    ),
                    padding: const EdgeInsets.fromLTRB(4, 2, 4, 2),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
                      AnimatedSize(
                        duration: const Duration(milliseconds: 180),
                        curve: Curves.easeOutCubic,
                        alignment: Alignment.topCenter,
                        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
                          if (ctl.attachments.isNotEmpty) _AttachmentBar(ctl: ctl),
                          if (ctl.refs.isNotEmpty) _RefBar(ctl: ctl),
                        ]),
                      ),
                      Focus(
                        onFocusChange: (_) => setState(() {}),
                        child: TextField(
                          controller: ctl.input,
                          focusNode: _focus,
                          minLines: 1,
                          maxLines: 8,
                          keyboardType: TextInputType.multiline,
                          textInputAction: TextInputAction.newline,
                          style: TextStyle(fontSize: c.body, color: c.text, height: 1.45),
                          cursorColor: c.accent,
                          decoration: InputDecoration(
                            isDense: true,
                            border: InputBorder.none,
                            contentPadding: EdgeInsets.symmetric(horizontal: 6, vertical: c.desktop ? 9 : 10),
                            hintText: ctl.busy ? _busyHint(context) : '给 Limon 发消息',
                            hintStyle: TextStyle(color: c.text2.withValues(alpha: 0.8), fontSize: c.body),
                          ),
                        ),
                      ),
                    ]),
                  ),
                  const SizedBox(height: 5),
                  Row(children: [
                    Builder(builder: (bctx) => LIconButton(LIcons.plus, tooltip: '添加', onPressed: () => _plus(bctx), box: c.desktop ? 28 : 34)),
                    const SizedBox(width: 2),
                    Expanded(
                      child: Row(children: [
                        Flexible(
                          child: Builder(
                            builder: (bctx) => LChipButton(
                              label: modelName,
                              tooltip: '模型',
                              onTap: () => pickModel(bctx, ctl),
                            ),
                          ),
                        ),
                        Builder(
                          builder: (bctx) => LChipButton(
                            icon: LIcons.permission(ctl.permission.name),
                            label: ctl.permission.short,
                            tooltip: '权限档位',
                            onTap: () => pickPermission(bctx, ctl),
                          ),
                        ),
                      ]),
                    ),
                    if (ctl.queued > 0) Padding(padding: const EdgeInsets.only(right: 8), child: Text('排队中 ${ctl.queued}', style: TextStyle(fontSize: c.small, color: c.text2))),
                    // AI 工作中：停止一直在；有内容时旁边多一个发送（点 = 插话，长按 / 右键选排队）
                    if (ctl.busy) _RoundButton(icon: LIcons.stop, tooltip: '停止', filledIcon: true, onTap: ctl.stop),
                    if (ctl.busy && ctl.canSend) const SizedBox(width: 6),
                    if (!ctl.busy || ctl.canSend)
                      Builder(
                        builder: (bctx) => _RoundButton(
                          icon: LIcons.send,
                          tooltip: ctl.busy ? _busySendTip(context) : '发送',
                          onTap: ctl.canSend ? () => ctl.send() : null,
                          onMore: ctl.busy && ctl.canSend ? () => _sendMenu(bctx) : null,
                          loading: ctl.sending,
                        ),
                      ),
                  ]),
                ]),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// worker 标签行：标签（图标 + 名字 + 在线点 + ×）与「+ Worker」
class _WorkerRow extends StatelessWidget {
  final SessionController ctl;
  const _WorkerRow({required this.ctl});

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    final app = Scope.of<AppState>(context);
    return Padding(
      padding: const EdgeInsets.only(left: 2, bottom: 2),
      child: Wrap(spacing: 6, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
        for (final id in ctl.workers) _WorkerTag(worker: app.worker(id), id: id, onRemove: () => ctl.toggleWorker(id)),
        Builder(
          builder: (bctx) => Pressable(
            onTap: () => pickWorkers(bctx, ctl),
            builder: (context, hovered, pressed) => Container(
              height: 24,
              padding: const EdgeInsets.symmetric(horizontal: 8),
              decoration: BoxDecoration(
                color: hovered ? c.hover : Colors.transparent,
                borderRadius: BorderRadius.circular(7),
                border: Border.all(color: c.divider),
              ),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Icon(LIcons.plus, size: 12, color: c.text2),
                const SizedBox(width: 3),
                Text('Worker', style: TextStyle(fontSize: c.small, color: c.text2)),
              ]),
            ),
          ),
        ),
      ]),
    );
  }
}

class _WorkerTag extends StatelessWidget {
  final WorkerInfo? worker;
  final String id;
  final VoidCallback onRemove;
  const _WorkerTag({required this.worker, required this.id, required this.onRemove});

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    final online = worker?.online ?? false;
    final fg = online ? c.text : c.text2;
    return Container(
      height: 24,
      padding: const EdgeInsets.only(left: 7, right: 2),
      // 落在输入区外框（浅灰）上：白底细边
      decoration: BoxDecoration(color: c.dark ? c.hover : c.bg, borderRadius: BorderRadius.circular(7), border: Border.all(color: c.divider)),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(LIcons.laptop, size: 13, color: fg),
        const SizedBox(width: 4),
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 140),
          child: Text(worker?.name ?? 'Worker', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: c.small, color: fg)),
        ),
        const SizedBox(width: 5),
        if (online) StatusDot(c.success, size: 6) else Text('离线', style: TextStyle(fontSize: c.small - 1, color: c.text2)),
        Pressable(
          onTap: onRemove,
          tooltip: '不再引用',
          builder: (context, hovered, pressed) => Padding(
            padding: const EdgeInsets.all(4),
            child: Icon(LIcons.close, size: 12, color: hovered ? c.text : c.text2),
          ),
        ),
      ]),
    );
  }
}

/// 待发送附件：缩略图条（上传进度、失败、删除）
class _AttachmentBar extends StatelessWidget {
  final SessionController ctl;
  const _AttachmentBar({required this.ctl});

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    return SizedBox(
      height: 64,
      child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 2), children: [
        for (final a in ctl.attachments)
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: Stack(clipBehavior: Clip.none, children: [
              Container(
                width: a.isImage ? 56 : 160,
                height: 56,
                decoration: BoxDecoration(
                  color: c.bg2,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: a.error != null ? c.danger : c.divider),
                ),
                clipBehavior: Clip.antiAlias,
                child: a.isImage && a.preview != null
                    ? Image.memory(a.preview!, fit: BoxFit.cover, gaplessPlayback: true, errorBuilder: (_, _, _) => Icon(LIcons.image, size: 18, color: c.text2))
                    : Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        child: Row(children: [
                          Icon(LIcons.file, size: 16, color: c.text2),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
                              Text(a.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: c.small, color: c.text)),
                              Text(a.error ?? fmtSize(a.size), maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: c.small - 1, color: a.error != null ? c.danger : c.text2)),
                            ]),
                          ),
                        ]),
                      ),
              ),
              if (a.uploading)
                Positioned(
                  left: 4,
                  right: 4,
                  bottom: 4,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(2),
                    child: LinearProgressIndicator(value: a.progress, minHeight: 3, backgroundColor: Colors.black.withValues(alpha: 0.2), color: c.primary),
                  ),
                ),
              Positioned(
                top: -6,
                right: -6,
                child: Pressable(
                  onTap: () => ctl.removeAttachment(a),
                  tooltip: '移除',
                  builder: (context, hovered, pressed) => Container(
                    width: 18,
                    height: 18,
                    decoration: BoxDecoration(color: hovered ? c.danger : c.text2, shape: BoxShape.circle, border: Border.all(color: c.bg, width: 1.5)),
                    child: const Icon(LIcons.close, size: 10, color: Colors.white),
                  ),
                ),
              ),
            ]),
          ),
      ]),
    );
  }
}

/// 引用的 worker 文件
class _RefBar extends StatelessWidget {
  final SessionController ctl;
  const _RefBar({required this.ctl});

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    final app = Scope.of<AppState>(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(2, 4, 2, 2),
      child: Wrap(spacing: 6, runSpacing: 6, children: [
        for (final r in ctl.refs)
          Container(
            padding: const EdgeInsets.fromLTRB(8, 4, 4, 4),
            decoration: BoxDecoration(color: c.bg2, borderRadius: BorderRadius.circular(8), border: Border.all(color: c.divider)),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(r.isDir ? LIcons.folder : LIcons.file, size: 14, color: c.text2),
              const SizedBox(width: 6),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 220),
                child: Tooltip(
                  message: '${app.worker(r.workerId)?.name ?? r.workerId}：${r.path}',
                  child: Text(r.path.split(RegExp(r'[/\\]')).lastWhere((e) => e.isNotEmpty, orElse: () => r.path), maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: c.small, color: c.text)),
                ),
              ),
              Pressable(
                onTap: () => ctl.removeRef(r),
                tooltip: '移除',
                builder: (context, hovered, _) => Padding(padding: const EdgeInsets.all(3), child: Icon(LIcons.close, size: 12, color: hovered ? c.danger : c.text2)),
              ),
            ]),
          ),
      ]),
    );
  }
}

/// 发送 / 停止圆按钮
class _RoundButton extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback? onTap;
  final bool loading;
  final bool filledIcon;

  /// 长按（手机）/ 右键（电脑）
  final VoidCallback? onMore;
  const _RoundButton({required this.icon, required this.tooltip, this.onTap, this.loading = false, this.filledIcon = false, this.onMore});

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    final enabled = onTap != null;
    final s = c.desktop ? 30.0 : 34.0;
    return Pressable(
      onTap: onTap,
      onLongPress: onMore,
      onSecondaryTap: onMore == null ? null : (_) => onMore!(),
      tooltip: tooltip,
      semanticLabel: tooltip,
      builder: (context, hovered, pressed) => Container(
        width: s,
        height: s,
        decoration: BoxDecoration(
          color: enabled ? (filledIcon ? c.text : c.primary) : c.hover,
          shape: BoxShape.circle,
        ),
        alignment: Alignment.center,
        child: loading
            ? LSpinner(size: 14, color: c.onPrimary)
            : filledIcon
                ? Container(width: 11, height: 11, decoration: BoxDecoration(color: c.bg, borderRadius: BorderRadius.circular(2)))
                : Icon(icon, size: 17, color: enabled ? c.onPrimary : c.text2),
      ),
    );
  }
}

/// 文件选择器没给类型时按扩展名猜
String guessMime(String name) {
  final ext = name.contains('.') ? name.split('.').last.toLowerCase() : '';
  return switch (ext) {
    'png' => 'image/png',
    'jpg' || 'jpeg' => 'image/jpeg',
    'gif' => 'image/gif',
    'webp' => 'image/webp',
    'heic' => 'image/heic',
    'bmp' => 'image/bmp',
    'svg' => 'image/svg+xml',
    'pdf' => 'application/pdf',
    'txt' || 'log' => 'text/plain',
    'md' => 'text/markdown',
    'json' => 'application/json',
    'csv' => 'text/csv',
    'zip' => 'application/zip',
    'mp4' => 'video/mp4',
    'mov' => 'video/quicktime',
    'mp3' => 'audio/mpeg',
    'doc' => 'application/msword',
    'docx' => 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
    'xls' => 'application/vnd.ms-excel',
    'xlsx' => 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
    _ => 'application/octet-stream',
  };
}
