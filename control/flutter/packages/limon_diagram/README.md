# limon_diagram

纯 Dart / Flutter 的 mermaid 图引擎：解析 → 布局 → Canvas 绘制，不依赖 WebView / JS。

```dart
final d = Diagram.parse(source);                 // 出错抛 DiagramException(message, line)
DiagramView(diagram: d, theme: DiagramTheme.light(textStyle));
final size = d.layout(theme).size;
final png = await d.toPng(theme, pixelRatio: 3);
final svg = d.toSvg(theme);
```

支持：flowchart / graph、sequenceDiagram、classDiagram、stateDiagram(-v2)、erDiagram、gantt、pie、mindmap、timeline、journey、quadrantChart、gitGraph。
