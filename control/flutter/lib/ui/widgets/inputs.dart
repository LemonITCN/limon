import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../theme.dart';

/// 统一样式的输入框：次级背景、圆角 10、聚焦时强调色描边。
class LTextField extends StatefulWidget {
  final TextEditingController? controller;
  final FocusNode? focusNode;
  final String? placeholder;
  final String? label;
  final bool obscure;
  final bool autofocus;
  final bool enabled;
  final int minLines;
  final int maxLines;
  final TextInputType? keyboardType;
  final TextInputAction? textInputAction;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;
  final Widget? suffix;
  final Widget? prefix;
  final List<String>? autofillHints;
  final List<TextInputFormatter>? inputFormatters;
  final TextStyle? style;
  final TextAlign textAlign;
  final bool monospace;

  const LTextField({
    super.key,
    this.controller,
    this.focusNode,
    this.placeholder,
    this.label,
    this.obscure = false,
    this.autofocus = false,
    this.enabled = true,
    this.minLines = 1,
    this.maxLines = 1,
    this.keyboardType,
    this.textInputAction,
    this.onChanged,
    this.onSubmitted,
    this.suffix,
    this.prefix,
    this.autofillHints,
    this.inputFormatters,
    this.style,
    this.textAlign = TextAlign.start,
    this.monospace = false,
  });

  @override
  State<LTextField> createState() => _LTextFieldState();
}

class _LTextFieldState extends State<LTextField> {
  FocusNode? _own;
  FocusNode get _focus => widget.focusNode ?? (_own ??= FocusNode());

  @override
  void initState() {
    super.initState();
    _focus.addListener(_onFocus);
  }

  void _onFocus() => setState(() {});

  @override
  void dispose() {
    _focus.removeListener(_onFocus);
    _own?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    final focused = _focus.hasFocus;
    final field = Container(
      constraints: BoxConstraints(minHeight: c.controlHeight + (c.desktop ? 2 : 0)),
      decoration: BoxDecoration(
        color: c.bg2,
        borderRadius: BorderRadius.circular(LimonRadius.control),
        border: Border.all(color: focused ? c.accent : c.divider, width: focused ? 1.5 : 1),
      ),
      padding: EdgeInsets.only(left: widget.prefix == null ? 12 : 4, right: widget.suffix == null ? 12 : 4),
      child: Row(children: [
        if (widget.prefix != null) widget.prefix!,
        Expanded(
          child: TextField(
            controller: widget.controller,
            focusNode: _focus,
            obscureText: widget.obscure,
            autofocus: widget.autofocus,
            enabled: widget.enabled,
            minLines: widget.minLines,
            maxLines: widget.obscure ? 1 : widget.maxLines,
            keyboardType: widget.keyboardType,
            textInputAction: widget.textInputAction,
            onChanged: widget.onChanged,
            onSubmitted: widget.onSubmitted,
            autofillHints: widget.autofillHints,
            inputFormatters: widget.inputFormatters,
            textAlign: widget.textAlign,
            autocorrect: false,
            enableSuggestions: !widget.obscure,
            style: (widget.style ?? TextStyle(fontSize: c.body, color: c.text)).copyWith(fontFamily: widget.monospace ? monoFont : null, fontFamilyFallback: widget.monospace ? c.monoFallback : null),
            cursorColor: c.accent,
            decoration: InputDecoration(
              isDense: true,
              border: InputBorder.none,
              contentPadding: EdgeInsets.symmetric(vertical: c.desktop ? 8 : 11),
              hintText: widget.placeholder,
              hintStyle: TextStyle(color: c.text2.withValues(alpha: 0.8), fontSize: c.body),
            ),
          ),
        ),
        if (widget.suffix != null) widget.suffix!,
      ]),
    );
    if (widget.label == null) return field;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
      Padding(
        padding: const EdgeInsets.only(left: 2, bottom: 6),
        child: Text(widget.label!, style: TextStyle(fontSize: c.small + 1, color: c.text2, fontWeight: FontWeight.w500)),
      ),
      field,
    ]);
  }
}

/// 等宽字体
const monoFont = 'Menlo';
const monoFallback = ['SF Mono', 'Consolas', 'DejaVu Sans Mono', 'Roboto Mono', 'monospace'];

/// 6 位验证码输入：自动聚焦，只收数字，输满（含粘贴整串）自动提交。
/// [recovery] 为真时改为恢复码输入（字母数字与 -，回车提交）。
class CodeInput extends StatefulWidget {
  final ValueChanged<String> onCompleted;
  final bool recovery;
  final bool enabled;
  final TextEditingController? controller;

  const CodeInput({super.key, required this.onCompleted, this.recovery = false, this.enabled = true, this.controller});

  @override
  State<CodeInput> createState() => _CodeInputState();
}

class _CodeInputState extends State<CodeInput> {
  late final TextEditingController _c = widget.controller ?? TextEditingController();
  final _focus = FocusNode();

  @override
  void dispose() {
    if (widget.controller == null) _c.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _changed(String v) {
    if (widget.recovery) return;
    final digits = v.replaceAll(RegExp(r'\D'), '');
    if (digits.length == 6) widget.onCompleted(digits);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    return LTextField(
      controller: _c,
      focusNode: _focus,
      autofocus: true,
      enabled: widget.enabled,
      placeholder: widget.recovery ? '恢复码' : '6 位验证码',
      keyboardType: widget.recovery ? TextInputType.visiblePassword : TextInputType.number,
      autofillHints: widget.recovery ? null : const [AutofillHints.oneTimeCode],
      textAlign: TextAlign.center,
      inputFormatters: widget.recovery
          ? [FilteringTextInputFormatter.allow(RegExp(r'[A-Za-z0-9\-]')), LengthLimitingTextInputFormatter(32)]
          // 粘贴「123 456」「123-456」也行：先去掉非数字再截 6 位
          : [_DigitsOnly(6)],
      style: TextStyle(fontSize: widget.recovery ? c.body + 1 : 22, letterSpacing: widget.recovery ? 1 : 8, fontWeight: FontWeight.w500, color: c.text),
      onChanged: _changed,
      onSubmitted: (v) {
        final t = widget.recovery ? v.trim() : v.replaceAll(RegExp(r'\D'), '');
        if (t.isNotEmpty) widget.onCompleted(t);
      },
    );
  }
}

class _DigitsOnly extends TextInputFormatter {
  final int max;
  _DigitsOnly(this.max);

  @override
  TextEditingValue formatEditUpdate(TextEditingValue oldValue, TextEditingValue newValue) {
    var d = newValue.text.replaceAll(RegExp(r'\D'), '');
    if (d.length > max) d = d.substring(0, max);
    return TextEditingValue(text: d, selection: TextSelection.collapsed(offset: d.length));
  }
}
