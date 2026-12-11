// 软键盘弹出时应用区域缩到键盘以上（lib/ui/keyboard_inset.dart）：
// 底部输入框贴着键盘、页面里拿到的是缩小后的尺寸且不再有键盘高度、键盘起落时页面状态和焦点不丢。
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:limon/ui/keyboard_inset.dart';

void main() {
  testWidgets('键盘弹出后底部输入框贴着键盘，键盘起落不丢焦点', (tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final focus = FocusNode();
    final controller = TextEditingController();
    late MediaQueryData inner;
    await tester.pumpWidget(MaterialApp(
      builder: (context, child) => KeyboardInset(child: child!),
      home: Builder(builder: (context) {
        inner = MediaQuery.of(context);
        return Material(
          child: Column(children: [
            const Expanded(child: SizedBox()),
            TextField(key: const Key('composer'), focusNode: focus, controller: controller),
          ]),
        );
      }),
    ));
    expect(tester.getBottomLeft(find.byKey(const Key('composer'))).dy, 800);

    focus.requestFocus();
    await tester.pump();
    await tester.enterText(find.byKey(const Key('composer')), '你好');

    // 键盘弹出 300
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await tester.pump();
    expect(tester.getBottomLeft(find.byKey(const Key('composer'))).dy, 500);
    expect(inner.size.height, 500);
    expect(inner.viewInsets.bottom, 0);
    expect(focus.hasFocus, isTrue);
    expect(controller.text, '你好');

    // 键盘收起
    tester.view.resetViewInsets();
    await tester.pump();
    expect(tester.getBottomLeft(find.byKey(const Key('composer'))).dy, 800);
    expect(focus.hasFocus, isTrue);
  });

  testWidgets('键盘弹出后底部面板不伸到键盘底下', (tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    addTearDown(tester.view.reset);

    await tester.pumpWidget(MaterialApp(
      builder: (context, child) => KeyboardInset(child: child!),
      home: Builder(
        builder: (context) => Material(
          child: Center(
            child: TextButton(
              onPressed: () => showModalBottomSheet<void>(
                context: context,
                isScrollControlled: true,
                constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.85),
                builder: (_) => ListView(children: [for (var i = 0; i < 40; i++) SizedBox(height: 40, child: Text('行 $i'))]),
              ),
              child: const Text('打开'),
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    final sheet = tester.getRect(find.byType(BottomSheet));
    expect(sheet.bottom, lessThanOrEqualTo(500));
    expect(sheet.top, greaterThanOrEqualTo(0));
  });
}
