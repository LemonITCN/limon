import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:limon_markdown/limon_markdown.dart';

/// 流式性能基准：约 5000 字、带代码块的消息，每次追加 20 字重建一次，统计单次耗时。
/// 跑法：flutter test test/benchmark_test.dart（测试环境是调试模式 JIT，实际发布版会快很多）。
String buildMessage() {
  final b = StringBuffer();
  var i = 0;
  while (b.length < 5000) {
    i++;
    b.writeln('## 第 $i 部分\n');
    b.writeln('这一段说明第 $i 步要做什么：先检查 `config.yaml` 里的 **端口** 与 *证书指纹*，再按顺序重启服务，必要时查看 [日志](https://example.com/log/$i)。\n');
    b.writeln('- 检查磁盘空间，剩余不足 10% 时先清理\n- 确认进程 `limon-server` 在运行\n  - 不在运行时用 `systemctl start` 启动\n');
    b.writeln('```python\nimport subprocess\n\ndef restart(name: str) -> int:\n    """重启服务并返回退出码"""\n    r = subprocess.run(["systemctl", "restart", name])\n    return r.returncode  # 0 表示成功\n```\n');
    b.writeln('| 项目 | 数值 | 说明 |\n|---|---:|---|\n| 端口 | 8443 | 对外 |\n| 进程 | $i | 当前 |\n');
    b.writeln('增长率约为 \$r = \\frac{\\Delta S}{S}\$，按 \$e^{rt}\$ 估算。\n');
  }
  return b.toString().substring(0, 5000);
}

void main() {
  testWidgets('5000 字流式追加 20 字重建耗时', (tester) async {
    final full = buildMessage();
    final style = LimonMarkdownStyle.light();
    Widget app(String text, {Key? key}) => Directionality(
      textDirection: TextDirection.ltr,
      child: MediaQuery(
        data: const MediaQueryData(),
        child: SingleChildScrollView(
          child: SizedBox(width: 720, child: LimonMarkdown(key: key, text: text, style: style, streaming: true)),
        ),
      ),
    );

    // 预热（JIT 编译、首次高亮）
    for (var n = 20; n <= 400; n += 20) {
      await tester.pumpWidget(app(full.substring(0, n)));
    }

    // 按缓存逐段复用（实际用法）
    final times = <int>[];
    for (var n = 20; n <= full.length; n += 20) {
      final sw = Stopwatch()..start();
      await tester.pumpWidget(app(full.substring(0, n)));
      sw.stop();
      times.add(sw.elapsedMicroseconds);
    }

    // 对照：每次整篇重建（换 key 丢掉缓存）
    final fullTimes = <int>[];
    for (var n = full.length - 400; n <= full.length; n += 20) {
      final sw = Stopwatch()..start();
      await tester.pumpWidget(app(full.substring(0, n), key: ValueKey(n)));
      sw.stop();
      fullTimes.add(sw.elapsedMicroseconds);
    }

    String stat(List<int> t) {
      final s = List<int>.of(t)..sort();
      double ms(int us) => us / 1000;
      final avg = s.reduce((a, b) => a + b) / s.length / 1000;
      return '平均 ${avg.toStringAsFixed(2)} ms，中位 ${ms(s[s.length ~/ 2]).toStringAsFixed(2)} ms，'
          'p95 ${ms(s[(s.length * 0.95).floor() - 1]).toStringAsFixed(2)} ms，最大 ${ms(s.last).toStringAsFixed(2)} ms（${s.length} 次）';
    }

    final tail = times.sublist(times.length - 50);
    // ignore: avoid_print
    print('[基准] 全程逐次追加 20 字：${stat(times)}');
    // ignore: avoid_print
    print('[基准] 最后 1000 字（正文 4000–5000 字时）：${stat(tail)}');
    // ignore: avoid_print
    print('[基准] 对照·整篇重建（5000 字）：${stat(fullTimes)}');
  });
}
