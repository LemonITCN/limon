/// 服务器地址：`host[:port][#sha256-<指纹>]`，也接受前面带 `https://`（与 crates/limon-net 的 ServerAddr 同规则）。
class ServerAddr {
  static const defaultPort = 8443;

  final String host;
  final int port;

  /// 证书 DER 的 SHA-256（小写十六进制）；null 表示按系统 CA 校验
  final String? fingerprint;

  const ServerAddr(this.host, this.port, this.fingerprint);

  static ServerAddr parse(String input) {
    var s = input.trim();
    if (s.isEmpty) throw const FormatException('请填写服务器地址');
    String main = s;
    String? fp;
    final hash = s.indexOf('#');
    if (hash >= 0) {
      main = s.substring(0, hash);
      fp = s.substring(hash + 1);
    }
    for (final p in ['https://', 'wss://']) {
      if (main.startsWith(p)) main = main.substring(p.length);
    }
    while (main.endsWith('/')) {
      main = main.substring(0, main.length - 1);
    }
    main = main.split('/').first;
    String? fingerprint;
    if (fp != null) {
      var f = fp.trim();
      for (final p in ['sha256-', 'sha256:']) {
        if (f.startsWith(p)) f = f.substring(p.length);
      }
      f = f.replaceAll(':', '').toLowerCase();
      if (f.length != 64 || !RegExp(r'^[0-9a-f]+$').hasMatch(f)) {
        throw const FormatException('服务器地址里的证书指纹不对（应为 #sha256- 加 64 位十六进制）');
      }
      fingerprint = f;
    }
    String host;
    int port = defaultPort;
    if (main.startsWith('[')) {
      final end = main.indexOf(']');
      if (end < 0) throw const FormatException('服务器地址格式不对');
      host = main.substring(1, end);
      final rest = main.substring(end + 1);
      if (rest.startsWith(':')) {
        port = _port(rest.substring(1));
      }
    } else {
      final i = main.lastIndexOf(':');
      if (i >= 0 && !main.substring(0, i).contains(':')) {
        host = main.substring(0, i);
        port = _port(main.substring(i + 1));
      } else {
        host = main;
      }
    }
    if (host.isEmpty) throw const FormatException('服务器地址格式不对');
    return ServerAddr(host, port, fingerprint);
  }

  static int _port(String s) {
    final p = int.tryParse(s);
    if (p == null || p <= 0 || p > 65535) throw const FormatException('端口不对');
    return p;
  }

  String get _hostForUrl => host.contains(':') ? '[$host]' : host;

  String get baseUrl => 'https://$_hostForUrl:$port';

  String wsUrl(String path) => 'wss://$_hostForUrl:$port$path';

  /// 规范化后的完整地址（存储、显示用）
  String get full => fingerprint == null ? '$_hostForUrl:$port' : '$_hostForUrl:$port#sha256-$fingerprint';

  /// 显示用：不带指纹
  String get display => '$_hostForUrl:$port';

  @override
  String toString() => full;
}
