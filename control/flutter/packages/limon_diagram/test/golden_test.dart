// golden 截图：每个示例浅色、深色各一张，存到 test/goldens/。
import 'package:flutter_test/flutter_test.dart';

import 'samples.dart';
import 'support.dart';

void main() {
  setUpAll(loadTestFont);
  for (final e in goldenSamples.entries) {
    testWidgets('golden ${e.key}', (t) async {
      await goldenPair(t, e.key, e.value);
    });
  }
}
