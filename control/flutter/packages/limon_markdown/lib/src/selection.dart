import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// 选择复制相关的小工具。

/// 横向滚动区域。
///
/// Flutter 的 Scrollable 会自己接管选择，全选复制时横向滚动里的文字会丢；
/// 这里让里面的文字直接登记到外层的选择容器，复制结果与浏览器一致。
class MdHScroll extends StatelessWidget {
  const MdHScroll({super.key, required this.child, this.padding});

  final Widget child;
  final EdgeInsetsGeometry? padding;

  @override
  Widget build(BuildContext context) {
    final registrar = SelectionContainer.maybeOf(context);
    return SelectionContainer.disabled(
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: padding,
        child: registrar == null ? child : SelectionRegistrarScope(registrar: registrar, child: child),
      ),
    );
  }
}

/// 把一段文字（含公式、行内代码占位）合成一个可选择单元，复制时不会被拆开。
class MdSelectionUnit extends StatefulWidget {
  const MdSelectionUnit({super.key, required this.child});

  final Widget child;

  @override
  State<MdSelectionUnit> createState() => _MdSelectionUnitState();
}

class _MdSelectionUnitState extends State<MdSelectionUnit> {
  final StaticSelectionContainerDelegate _delegate = StaticSelectionContainerDelegate();

  @override
  void dispose() {
    _delegate.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SelectionContainer(delegate: _delegate, child: widget.child);
}

/// 正文整体的选择容器：块与块之间复制出来用换行分隔。
class MdSelectionRoot extends StatefulWidget {
  const MdSelectionRoot({super.key, required this.child});

  final Widget child;

  @override
  State<MdSelectionRoot> createState() => _MdSelectionRootState();
}

class _MdSelectionRootState extends State<MdSelectionRoot> {
  final _JoinDelegate _delegate = _JoinDelegate();

  @override
  void dispose() {
    _delegate.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SelectionContainer(delegate: _delegate, child: widget.child);
}

class _JoinDelegate extends StaticSelectionContainerDelegate {
  @override
  SelectedContent? getSelectedContent() {
    final parts = <String>[
      for (final s in selectables)
        if (s.getSelectedContent() case final SelectedContent d) d.plainText,
    ];
    if (parts.isEmpty) return null;
    return SelectedContent(plainText: parts.join('\n'));
  }
}
