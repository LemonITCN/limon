import 'package:flutter/painting.dart';
import 'package:re_highlight/re_highlight.dart';
import 'package:re_highlight/languages/bash.dart';
import 'package:re_highlight/languages/c.dart';
import 'package:re_highlight/languages/cmake.dart';
import 'package:re_highlight/languages/cpp.dart';
import 'package:re_highlight/languages/csharp.dart';
import 'package:re_highlight/languages/css.dart';
import 'package:re_highlight/languages/dart.dart';
import 'package:re_highlight/languages/diff.dart';
import 'package:re_highlight/languages/dockerfile.dart';
import 'package:re_highlight/languages/go.dart';
import 'package:re_highlight/languages/graphql.dart';
import 'package:re_highlight/languages/groovy.dart';
import 'package:re_highlight/languages/http.dart';
import 'package:re_highlight/languages/ini.dart';
import 'package:re_highlight/languages/java.dart';
import 'package:re_highlight/languages/javascript.dart';
import 'package:re_highlight/languages/json.dart';
import 'package:re_highlight/languages/kotlin.dart';
import 'package:re_highlight/languages/latex.dart';
import 'package:re_highlight/languages/less.dart';
import 'package:re_highlight/languages/lua.dart';
import 'package:re_highlight/languages/makefile.dart';
import 'package:re_highlight/languages/markdown.dart';
import 'package:re_highlight/languages/nginx.dart';
import 'package:re_highlight/languages/objectivec.dart';
import 'package:re_highlight/languages/perl.dart';
import 'package:re_highlight/languages/php.dart';
import 'package:re_highlight/languages/plaintext.dart';
import 'package:re_highlight/languages/powershell.dart';
import 'package:re_highlight/languages/properties.dart';
import 'package:re_highlight/languages/protobuf.dart';
import 'package:re_highlight/languages/python.dart';
import 'package:re_highlight/languages/r.dart';
import 'package:re_highlight/languages/ruby.dart';
import 'package:re_highlight/languages/rust.dart';
import 'package:re_highlight/languages/scala.dart';
import 'package:re_highlight/languages/scss.dart';
import 'package:re_highlight/languages/shell.dart';
import 'package:re_highlight/languages/sql.dart';
import 'package:re_highlight/languages/swift.dart';
import 'package:re_highlight/languages/typescript.dart';
import 'package:re_highlight/languages/vim.dart';
import 'package:re_highlight/languages/xml.dart';
import 'package:re_highlight/languages/yaml.dart';

/// 代码高亮（纯 Dart，re_highlight 即 highlight.js 的移植）。
class CodeHighlighter {
  CodeHighlighter._() {
    _hl.registerLanguages(_languages);
    // 常见别名补齐
    _alias.addAll({
      'js': 'javascript', 'jsx': 'javascript', 'mjs': 'javascript', 'cjs': 'javascript',
      'ts': 'typescript', 'tsx': 'typescript',
      'py': 'python', 'rb': 'ruby', 'rs': 'rust', 'kt': 'kotlin', 'kts': 'kotlin',
      'sh': 'bash', 'zsh': 'bash', 'console': 'shell', 'shellsession': 'shell',
      'ps': 'powershell', 'ps1': 'powershell', 'pwsh': 'powershell',
      'html': 'xml', 'htm': 'xml', 'svg': 'xml', 'xhtml': 'xml', 'plist': 'xml', 'vue': 'xml',
      'yml': 'yaml', 'toml': 'ini', 'conf': 'ini', 'cs': 'csharp', 'c#': 'csharp',
      'c++': 'cpp', 'cc': 'cpp', 'h': 'c', 'hpp': 'cpp', 'objc': 'objectivec', 'm': 'objectivec',
      'golang': 'go', 'docker': 'dockerfile', 'md': 'markdown', 'tex': 'latex',
      'text': 'plaintext', 'txt': 'plaintext', 'plain': 'plaintext', 'proto': 'protobuf',
      'gql': 'graphql', 'jsonc': 'json', 'json5': 'json', 'patch': 'diff', 'mk': 'makefile',
      'postgres': 'sql', 'postgresql': 'sql', 'mysql': 'sql', 'sqlite': 'sql',
    });
  }

  static final CodeHighlighter instance = CodeHighlighter._();

  final Highlight _hl = Highlight();
  final Map<String, String> _alias = {};

  static final Map<String, Mode> _languages = {
    'bash': langBash, 'c': langC, 'cmake': langCmake, 'cpp': langCpp, 'csharp': langCsharp,
    'css': langCss, 'dart': langDart, 'diff': langDiff, 'dockerfile': langDockerfile, 'go': langGo,
    'graphql': langGraphql, 'groovy': langGroovy, 'http': langHttp, 'ini': langIni, 'java': langJava,
    'javascript': langJavascript, 'json': langJson, 'kotlin': langKotlin, 'latex': langLatex,
    'less': langLess, 'lua': langLua, 'makefile': langMakefile, 'markdown': langMarkdown,
    'nginx': langNginx, 'objectivec': langObjectivec, 'perl': langPerl, 'php': langPhp,
    'plaintext': langPlaintext, 'powershell': langPowershell, 'properties': langProperties,
    'protobuf': langProtobuf, 'python': langPython, 'r': langR, 'ruby': langRuby, 'rust': langRust,
    'scala': langScala, 'scss': langScss, 'shell': langShell, 'sql': langSql, 'swift': langSwift,
    'typescript': langTypescript, 'vim': langVim, 'xml': langXml, 'yaml': langYaml,
  };

  /// 自动识别时只在这些常见语言里挑（全挑太慢）。
  static const List<String> _autoSubset = [
    'bash', 'c', 'cpp', 'csharp', 'css', 'dart', 'diff', 'go', 'java', 'javascript', 'json',
    'kotlin', 'python', 'rust', 'sql', 'swift', 'typescript', 'xml', 'yaml', 'ini', 'php', 'ruby',
  ];

  final Map<String, TextSpan> _cache = {};

  /// 能不能识别这种语言标记。
  String? resolve(String lang) {
    final l = lang.toLowerCase();
    if (_languages.containsKey(l)) return l;
    final a = _alias[l];
    if (a != null) return a;
    for (final e in _languages.entries) {
      final aliases = e.value.aliases;
      if (aliases != null && aliases.contains(l)) return e.key;
    }
    return null;
  }

  /// 把代码高亮成 TextSpan。[auto] 为真且没有语言标记时自动识别（短代码才识别）。
  TextSpan highlight(String code, String lang, Map<String, TextStyle> theme, {bool auto = true}) {
    final key = '${identityHashCode(theme)}|$lang|$auto|$code';
    final hit = _cache[key];
    if (hit != null) return hit;
    TextSpan span;
    try {
      final resolved = lang.isEmpty ? null : resolve(lang);
      HighlightResult? result;
      if (resolved != null && resolved != 'plaintext') {
        result = _hl.highlight(code: code, language: resolved);
      } else if (lang.isEmpty && auto && code.length < 5000) {
        final r = _hl.highlightAuto(code, _autoSubset);
        if (r.relevance >= 5) result = r;
      }
      if (result == null) {
        span = TextSpan(text: code);
      } else {
        final renderer = _SpanRenderer(theme);
        result.render(renderer);
        span = renderer.span;
      }
    } catch (_) {
      span = TextSpan(text: code);
    }
    if (_cache.length > 300) _cache.clear();
    _cache[key] = span;
    return span;
  }
}

/// 把高亮结果转成 TextSpan：子节点没有配色时沿用父节点的配色。
class _SpanRenderer implements HighlightRenderer {
  _SpanRenderer(this.theme);

  final Map<String, TextStyle> theme;
  final List<List<InlineSpan>> _stack = [[]];
  final List<TextStyle?> _styles = [];

  TextSpan get span => TextSpan(children: _stack.first);

  TextStyle? _styleFor(String? scope) {
    if (scope == null) return null;
    // 'title.function_' → 'title'；'meta keyword' 之类取第一个
    final head = scope.split(RegExp(r'[. ]')).first;
    return theme[scope] ?? theme[head];
  }

  @override
  void addText(String text) {
    _stack.last.add(TextSpan(text: text));
  }

  @override
  void openNode(DataNode node) {
    _styles.add(_styleFor(node.scope));
    _stack.add([]);
  }

  @override
  void closeNode(DataNode node) {
    final children = _stack.removeLast();
    final style = _styles.removeLast();
    _stack.last.add(TextSpan(style: style, children: children));
  }
}
