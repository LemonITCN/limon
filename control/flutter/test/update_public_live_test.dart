// 真去官网与 GitHub 查 control 最新版、下载签名清单验签（要联网，平时跳过：LIMON_LIVE=1 flutter test test/update_public_live_test.dart）。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:limon/platform/update_core.dart';
import 'package:limon/platform/update_public.dart';

void main() {
  test('官网 / GitHub 最新版能查到并验签', () async {
    final r = (await fetchPublicLatest('0.0.1'))!;
    final sums = await downloadPublic(r.sumsUrl, r.sumsFallback, '0.0.1');
    final sig = String.fromCharCodes(await downloadPublic(r.sigUrl, r.sigFallback, '0.0.1'));
    expect(await verifySums(sums, sig), isTrue);
    for (final k in PackageKind.values) {
      expect(pickAsset(r.files, r.version, k), isNotNull, reason: '$k');
    }
    // ignore: avoid_print
    print('${r.version} ${r.source} ${r.files.length} files');
  }, timeout: const Timeout(Duration(minutes: 2)), skip: Platform.environment['LIMON_LIVE'] == null);
}
