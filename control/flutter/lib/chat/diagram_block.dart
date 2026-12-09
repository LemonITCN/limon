/// 流程图（mermaid）适配层：用 packages/limon_diagram 解析并绘制；解析出错显示错误 + 源码。
library;

import 'package:limon_diagram/limon_diagram.dart';
import 'package:material_ui/material_ui.dart';

import '../ui/theme.dart';
import '../ui/widgets/inputs.dart' show monoFont;

/// 按当前主题（浅 / 深色、字体）生成流程图配色
DiagramTheme diagramThemeOf(BuildContext context) {
  final c = context.lc;
  final base = Theme.of(context).textTheme.bodyMedium;
  final ts = TextStyle(fontFamily: base?.fontFamily, fontFamilyFallback: base?.fontFamilyFallback, fontSize: 14, height: 1.3);
  return c.dark ? DiagramTheme.dark(ts) : DiagramTheme.light(ts);
}

/// 解析流程图；不能解析时返回错误文字
(Diagram?, String?) parseDiagram(String code) {
  try {
    return (Diagram.parse(code), null);
  } on DiagramException catch (e) {
    return (null, e.line != null ? '第 ${e.line} 行：${e.message}' : e.message);
  } catch (e) {
    return (null, '$e');
  }
}

/// 对话里的流程图：宽度不超过可用宽度（太宽时等比缩小，点开查看器看高清）。
class DiagramBlock extends StatelessWidget {
  final String code;
  const DiagramBlock(this.code, {super.key});

  @override
  Widget build(BuildContext context) {
    final (d, err) = parseDiagram(code);
    if (d == null) return DiagramError(code: code, message: err ?? '');
    final theme = diagramThemeOf(context);
    final Size size;
    try {
      size = d.layout(theme).size;
    } catch (e) {
      return DiagramError(code: code, message: '$e');
    }
    return LayoutBuilder(
      builder: (context, cons) {
        final maxW = cons.maxWidth.isFinite ? cons.maxWidth : size.width;
        final k = size.width > maxW ? maxW / size.width : 1.0;
        return SizedBox(
          width: size.width * k,
          height: size.height * k,
          child: FittedBox(fit: BoxFit.contain, child: DiagramView(diagram: d, theme: theme)),
        );
      },
    );
  }
}

/// 流程图语法有误：错误说明 + 源码
class DiagramError extends StatelessWidget {
  final String code;
  final String message;
  const DiagramError({super.key, required this.code, required this.message});

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    return SizedBox(
      width: double.infinity,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('流程图语法有误，显示源码${message.isEmpty ? '' : '（$message）'}', style: TextStyle(fontSize: c.small, color: c.danger)),
        const SizedBox(height: 8),
        Text(code, style: TextStyle(fontFamily: monoFont, fontFamilyFallback: c.monoFallback, fontSize: 12.5, height: 1.5, color: c.text)),
      ]),
    );
  }
}
