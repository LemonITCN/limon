/// 「填写登录信息」卡片（docs/worker-browser.md 3.4）：选保存过的账号或新建（用户名、密码、保存），
/// 验证码等其他字段一个个输入框。提交走 `POST /api/sessions/{id}/secret`，内容只发给服务器，不进对话记录；取消走确认接口。
library;

import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';

import '../core/client.dart';
import '../models/models.dart';
import '../state/session_controller.dart';
import '../ui/widgets.dart';

/// 正在填的内容（卡片重建、滚出屏幕再回来时保留）
class _SecretForm {
  String account;
  final TextEditingController username = TextEditingController();
  final TextEditingController password = TextEditingController();
  bool save = true;
  final Map<int, TextEditingController> values = {};
  String error = '';
  bool sent = false;
  _SecretForm(this.account);

  TextEditingController value(int i) => values.putIfAbsent(i, TextEditingController.new);
}

final _forms = Expando<_SecretForm>();

class SecretField {
  final String kind;
  final String label;
  const SecretField(this.kind, this.label);
}

class SavedCredential {
  final String id;
  final String username;
  final int lastUsedAt;
  const SavedCredential(this.id, this.username, this.lastUsedAt);
}

/// `ConfirmInfo.secret` 解析
class SecretRequest {
  final String origin;
  final List<SecretField> fields;
  final List<SavedCredential> saved;
  const SecretRequest(this.origin, this.fields, this.saved);

  factory SecretRequest.fromJson(Json j) => SecretRequest(
        jStr(j['origin']),
        jList(j['fields'], (f) => SecretField(jStr(f['kind'], 'text'), jStr(f['label']))),
        jList(j['saved'], (s) => SavedCredential(jStr(s['id']), jStr(s['username']), jInt(s['last_used_at']))),
      );

  bool get hasUser => fields.any((f) => f.kind == 'username');
  bool get hasPassword => fields.any((f) => f.kind == 'password');
}

/// 卡片里的表单部分与「取消」「填写」按钮（外框、标题由确认卡片画）
class SecretForm extends StatefulWidget {
  final ConfirmEntry entry;
  final SessionController ctl;
  const SecretForm(this.entry, this.ctl, {super.key});

  @override
  State<SecretForm> createState() => _SecretFormState();
}

class _SecretFormState extends State<SecretForm> {
  late final SecretRequest req = SecretRequest.fromJson(widget.entry.info.secret ?? const {});

  _SecretForm get f => _forms[widget.entry] ??= _SecretForm(req.saved.isNotEmpty ? req.saved.first.id : 'new');

  bool get _locked => f.sent || widget.entry.sending;

  String _label(SecretField x) => x.label.isNotEmpty ? x.label : (x.kind == 'code' ? '验证码' : x.kind == 'username' ? '用户名' : x.kind == 'password' ? '密码' : '内容');

  /// 收集填写的内容；没填完返回错误文字
  (Json?, String?) _answer() {
    final body = <String, dynamic>{'confirm_id': widget.entry.info.id, 'save': false};
    if (req.hasUser || req.hasPassword) {
      if (f.account != 'new') {
        body['credential_id'] = f.account;
      } else {
        if (req.hasPassword && f.password.text.isEmpty) return (null, '请填写密码');
        if (req.hasUser && !req.hasPassword && f.username.text.trim().isEmpty) return (null, '请填写用户名');
        body['username'] = f.username.text.trim();
        body['password'] = f.password.text;
        body['save'] = req.hasPassword && f.save;
      }
    }
    final values = <String, String>{};
    for (var i = 0; i < req.fields.length; i++) {
      final x = req.fields[i];
      if (x.kind == 'username' || x.kind == 'password') continue;
      final v = f.value(i).text.trim();
      if (v.isEmpty) return (null, '请填写「${_label(x)}」');
      values['$i'] = v;
    }
    body['values'] = values;
    return (body, null);
  }

  Future<void> _submit() async {
    final (body, err) = _answer();
    if (err != null) {
      setState(() => f.error = err);
      return;
    }
    final ctl = widget.ctl;
    final c = ctl.app.client, sid = ctl.sessionId;
    if (c == null || sid == null) return;
    setState(() {
      f.error = '';
      f.sent = true;
    });
    try {
      await c.post('/api/sessions/$sid/secret', body);
    } on LimonError catch (e) {
      if (!mounted) return;
      setState(() {
        f.sent = false;
        f.error = e.message;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    final dis = _locked;
    final rows = <Widget>[
      Row(children: [
        Icon(LucideIcons.globe, size: 14, color: c.text2),
        const SizedBox(width: 6),
        Flexible(child: Text(req.origin, style: TextStyle(fontSize: c.small + 1, color: c.text2))),
      ]),
    ];
    if (req.hasUser || req.hasPassword) {
      if (req.saved.isNotEmpty) {
        rows.add(Container(
          decoration: BoxDecoration(color: c.dark ? c.bg : c.bg, borderRadius: BorderRadius.circular(8), border: Border.all(color: c.divider)),
          clipBehavior: Clip.antiAlias,
          child: Column(children: [
            for (final a in req.saved) ...[
              _Radio(
                on: f.account == a.id,
                label: a.username.isEmpty ? '（无用户名）' : a.username,
                meta: a.lastUsedAt > 0 ? '上次使用 ${_day(a.lastUsedAt)}' : '',
                onTap: dis ? null : () => setState(() => f.account = a.id),
              ),
              Divider(height: 1, color: c.divider),
            ],
            _Radio(on: f.account == 'new', label: '新建账号', onTap: dis ? null : () => setState(() => f.account = 'new')),
          ]),
        ));
      }
      if (f.account == 'new') {
        if (req.hasUser) {
          rows.add(_Field(label: _label(req.fields.firstWhere((x) => x.kind == 'username')), controller: f.username, enabled: !dis));
        }
        if (req.hasPassword) {
          rows.add(_Field(label: _label(req.fields.firstWhere((x) => x.kind == 'password')), controller: f.password, obscure: true, enabled: !dis));
          rows.add(Pressable(
            onTap: dis ? null : () => setState(() => f.save = !f.save),
            builder: (context, hovered, pressed) => Row(mainAxisSize: MainAxisSize.min, children: [
              LCheck(f.save),
              const SizedBox(width: 8),
              Text('保存这个账号，下次可以直接选', style: TextStyle(fontSize: c.small + 1, color: c.text2)),
            ]),
          ));
        }
      }
    }
    for (var i = 0; i < req.fields.length; i++) {
      final x = req.fields[i];
      if (x.kind == 'username' || x.kind == 'password') continue;
      rows.add(_Field(label: _label(x), controller: f.value(i), enabled: !dis, number: x.kind == 'code'));
    }
    if (f.error.isNotEmpty) rows.add(Text(f.error, style: TextStyle(fontSize: c.small + 1, color: c.danger)));
    rows.add(Align(
      alignment: Alignment.centerRight,
      child: Wrap(spacing: 8, children: [
        LButton('取消', onPressed: dis ? null : () {
          f.sent = true;
          widget.ctl.confirm(widget.entry, approve: false);
        }),
        LButton.primary('填写', loading: f.sent && !widget.entry.resolved, onPressed: dis ? null : _submit),
      ]),
    ));
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      for (var i = 0; i < rows.length; i++) ...[if (i > 0) const SizedBox(height: 8), rows[i]],
    ]);
  }

  static String _day(int ms) {
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    return '${d.month}月${d.day}日';
  }
}

class _Radio extends StatelessWidget {
  final bool on;
  final String label;
  final String meta;
  final VoidCallback? onTap;
  const _Radio({required this.on, required this.label, this.meta = '', this.onTap});

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    return Pressable(
      onTap: onTap,
      builder: (context, hovered, pressed) => Container(
        color: hovered ? c.hover : Colors.transparent,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        child: Row(children: [
          Container(
            width: 16,
            height: 16,
            decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: on ? c.accent : c.text2.withValues(alpha: 0.6), width: on ? 5 : 1.5)),
          ),
          const SizedBox(width: 8),
          Expanded(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: c.body - 1, color: c.text))),
          if (meta.isNotEmpty) Text(meta, style: TextStyle(fontSize: c.small, color: c.text2)),
        ]),
      ),
    );
  }
}

class _Field extends StatelessWidget {
  final String label;
  final TextEditingController controller;
  final bool obscure;
  final bool enabled;
  final bool number;
  const _Field({required this.label, required this.controller, this.obscure = false, this.enabled = true, this.number = false});

  @override
  Widget build(BuildContext context) => LTextField(
        label: label,
        controller: controller,
        obscure: obscure,
        enabled: enabled,
        keyboardType: number ? TextInputType.number : null,
        autofillHints: const [],
      );
}
