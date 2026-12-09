// 源码预处理：front matter、%%{init}%% 指令、%% 注释，保留行号。
import 'dart:convert';

/// 解析出错：message 为中文说明，line 为出错行号（从 1 开始，未知为 null）。
class DiagramException implements Exception {
  final String message;
  final int? line;

  const DiagramException(this.message, [this.line]);

  @override
  String toString() => line == null ? message : '第 $line 行：$message';
}

class SrcLine {
  final int no;
  final String text;

  const SrcLine(this.no, this.text);

  String get trimmed => text.trim();

  @override
  String toString() => '$no:$text';
}

class Preprocessed {
  final List<SrcLine> lines;
  final String? theme;
  final Map<String, String> themeVars;
  final String? title;
  final Map<String, dynamic> config;

  const Preprocessed(this.lines, this.theme, this.themeVars, this.title, this.config);
}

Preprocessed preprocess(String source) {
  final raw = source.replaceAll('\r\n', '\n').replaceAll('\r', '\n').replaceAll('\t', '    ').split('\n');
  String? theme;
  String? title;
  final vars = <String, String>{};
  final config = <String, dynamic>{};
  var start = 0;

  // YAML front matter
  while (start < raw.length && raw[start].trim().isEmpty) {
    start++;
  }
  if (start < raw.length && raw[start].trim() == '---') {
    var end = start + 1;
    while (end < raw.length && raw[end].trim() != '---') {
      end++;
    }
    if (end < raw.length) {
      final fm = raw.sublist(start + 1, end);
      _parseFrontMatter(fm, (t) => title = t, (t) => theme = t, vars);
      start = end + 1;
    }
  }

  final lines = <SrcLine>[];
  final joined = <String>[];
  for (var i = start; i < raw.length; i++) {
    joined.add(raw[i]);
  }
  // %%{ ... }%% 可能跨行
  final text = joined.join('\n');
  final directive = RegExp(r'%%\{([\s\S]*?)\}%%');
  for (final m in directive.allMatches(text)) {
    final body = m[1]!.trim();
    final mm = RegExp(r'^(init|initialize|config)\s*:\s*([\s\S]*)$').firstMatch(body);
    if (mm != null) {
      final obj = _looseJson(mm[2]!.trim());
      if (obj is Map) {
        if (obj['theme'] is String) theme = obj['theme'] as String;
        final tv = obj['themeVariables'];
        if (tv is Map) {
          tv.forEach((k, v) => vars['$k'] = '$v');
        }
        obj.forEach((k, v) => config['$k'] = v);
      }
    }
  }
  // 去掉指令但保留行数
  final cleaned = text.replaceAllMapped(directive, (m) => '\n' * '\n'.allMatches(m[0]!).length);
  final cl = cleaned.split('\n');
  for (var i = 0; i < cl.length; i++) {
    var l = cl[i];
    final t = l.trimLeft();
    if (t.startsWith('%%')) continue;
    // 行尾注释（不在引号里）
    final ci = _commentIndex(l);
    if (ci >= 0) l = l.substring(0, ci);
    if (l.trim().isEmpty) continue;
    lines.add(SrcLine(start + i + 1, l));
  }
  return Preprocessed(lines, theme, vars, title, config);
}

int _commentIndex(String l) {
  var inQuote = false;
  for (var i = 0; i < l.length - 1; i++) {
    final c = l[i];
    if (c == '"') inQuote = !inQuote;
    if (!inQuote && c == '%' && l[i + 1] == '%') return i;
  }
  return -1;
}

void _parseFrontMatter(List<String> fm, void Function(String) onTitle, void Function(String) onTheme,
    Map<String, String> vars) {
  var inVars = false;
  var varsIndent = 0;
  for (final l in fm) {
    final t = l.trim();
    if (t.isEmpty) continue;
    final indent = l.length - l.trimLeft().length;
    final m = RegExp(r'^([A-Za-z0-9_]+)\s*:\s*(.*)$').firstMatch(t);
    if (m == null) continue;
    final k = m[1]!, v = _unquote(m[2]!.trim());
    if (inVars && indent > varsIndent) {
      if (v.isNotEmpty) vars[k] = v;
      continue;
    }
    inVars = false;
    if (k == 'title' && indent == 0) onTitle(v);
    if (k == 'theme') onTheme(v);
    if (k == 'themeVariables') {
      inVars = true;
      varsIndent = indent;
    }
  }
}

String _unquote(String s) {
  if (s.length >= 2 && ((s.startsWith('"') && s.endsWith('"')) || (s.startsWith("'") && s.endsWith("'")))) {
    return s.substring(1, s.length - 1);
  }
  return s;
}

/// mermaid 指令里常是单引号、键不带引号的「宽松 JSON」，尽量转成标准 JSON 再解析。
Object? _looseJson(String s) {
  try {
    return jsonDecode(s);
  } catch (_) {}
  var t = s.replaceAll("'", '"');
  t = t.replaceAllMapped(RegExp(r'([{,]\s*)([A-Za-z_][A-Za-z0-9_\-]*)\s*:'), (m) => '${m[1]}"${m[2]}":');
  t = t.replaceAll(RegExp(r',\s*([}\]])'), r'$1');
  try {
    return jsonDecode(t);
  } catch (_) {
    // 最后退路：只抓 theme
    final m = RegExp(r'''theme["']?\s*:\s*["']([a-zA-Z]+)["']''').firstMatch(s);
    if (m != null) return {'theme': m[1]};
    return null;
  }
}

/// 去掉两端引号。
String unquote(String s) => _unquote(s.trim());

/// 第一个出现的关键字（图类型）。
String firstWord(String s) {
  final m = RegExp(r'^\s*([A-Za-z\-]+)').firstMatch(s);
  return m?[1] ?? '';
}
