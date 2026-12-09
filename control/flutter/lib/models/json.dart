/// JSON 解析的容错小工具：字段缺失、类型不对时给默认值，不抛异常（服务器加字段、老服务器少字段都能用）。
library;

typedef Json = Map<String, dynamic>;

String jStr(Object? v, [String def = '']) {
  if (v is String) return v;
  if (v == null) return def;
  if (v is num || v is bool) return v.toString();
  return def;
}

String? jStrOrNull(Object? v) {
  if (v is String) return v.isEmpty ? null : v;
  return null;
}

int jInt(Object? v, [int def = 0]) {
  if (v is int) return v;
  if (v is num) return v.toInt();
  if (v is String) return int.tryParse(v) ?? def;
  return def;
}

bool jBool(Object? v, [bool def = false]) {
  if (v is bool) return v;
  if (v is num) return v != 0;
  if (v is String) return v == 'true' || v == '1';
  return def;
}

Json jMap(Object? v) => v is Map ? v.cast<String, dynamic>() : <String, dynamic>{};

Json? jMapOrNull(Object? v) => v is Map ? v.cast<String, dynamic>() : null;

List<T> jList<T>(Object? v, T Function(Json) f) {
  if (v is! List) return <T>[];
  final out = <T>[];
  for (final e in v) {
    if (e is Map) {
      try {
        out.add(f(e.cast<String, dynamic>()));
      } catch (_) {}
    }
  }
  return out;
}

List<String> jStrList(Object? v) {
  if (v is! List) return const [];
  return [for (final e in v) if (e is String) e];
}
