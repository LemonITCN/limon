import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:limon_markdown/limon_markdown.dart';

/// golden 用的真字体：Lucide、KaTeX（来自依赖包的 FontManifest），中文与等宽字体从本机找。
const testSans = 'TestSans';
const testMono = 'TestMono';

bool _loaded = false;

/// 本机能找到的中文字体（按顺序取第一个存在的）。
const _sansCandidates = [
  ['/Applications/Navicat Premium.app/Contents/Resources/fonts/NotoSansSC-Regular.ttf', '/Applications/Navicat Premium.app/Contents/Resources/fonts/NotoSansSC-Bold.ttf'],
  ['/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc', '/usr/share/fonts/opentype/noto/NotoSansCJK-Bold.ttc'],
  ['/System/Library/Fonts/Hiragino Sans GB.ttc'],
  ['C:/Windows/Fonts/msyh.ttc', 'C:/Windows/Fonts/msyhbd.ttc'],
];
const _monoCandidates = [
  '/System/Library/Fonts/SFNSMono.ttf',
  '/System/Library/Fonts/Menlo.ttc',
  '/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf',
  'C:/Windows/Fonts/consola.ttf',
];

Future<void> loadTestFonts() async {
  if (_loaded) return;
  _loaded = true;
  final manifest = json.decode(await rootBundle.loadString('FontManifest.json')) as List<dynamic>;
  for (final f in manifest) {
    final loader = FontLoader(f['family'] as String);
    for (final a in f['fonts'] as List<dynamic>) {
      loader.addFont(rootBundle.load(a['asset'] as String));
    }
    await loader.load();
  }
  for (final set in _sansCandidates) {
    if (!File(set.first).existsSync()) continue;
    final loader = FontLoader(testSans);
    for (final p in set) {
      if (File(p).existsSync()) loader.addFont(_file(p));
    }
    await loader.load();
    break;
  }
  for (final p in _monoCandidates) {
    if (!File(p).existsSync()) continue;
    final loader = FontLoader(testMono)..addFont(_file(p));
    await loader.load();
    break;
  }
}

Future<ByteData> _file(String path) async => ByteData.sublistView(await File(path).readAsBytes());

LimonMarkdownStyle testStyle({required bool dark, double fontSize = 15}) {
  return dark
      ? LimonMarkdownStyle.dark(fontSize: fontSize, fontFamily: testSans, fontFamilyFallback: const [], monoFontFamily: testMono, monoFontFamilyFallback: const [testSans])
      : LimonMarkdownStyle.light(fontSize: fontSize, fontFamily: testSans, fontFamilyFallback: const [], monoFontFamily: testMono, monoFontFamilyFallback: const [testSans]);
}
