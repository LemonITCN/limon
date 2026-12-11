/// 连接诊断：连不上服务器时一步步试，说清卡在哪一步——域名解析（解析到哪些 IP）、
/// 和每个 IP 建立 TCP 连接、TLS 握手与证书。结果给人看，也方便复制发给管理员。
library;

import 'dart:async';
import 'dart:io';

import 'client.dart' show sha256Hex;
import 'server_addr.dart';

class DiagStep {
  final String title;
  final bool ok;
  final String detail;
  const DiagStep(this.title, this.ok, this.detail);
}

class Diagnosis {
  final List<DiagStep> steps;
  const Diagnosis(this.steps);

  bool get ok => steps.every((s) => s.ok);

  /// 一句话结论
  String get summary {
    final bad = steps.where((s) => !s.ok).firstOrNull;
    return bad == null ? '每一步都正常' : '卡在「${bad.title}」';
  }

  String get text => [for (final s in steps) '${s.ok ? '[正常]' : '[失败]'} ${s.title}：${s.detail}'].join('\n');
}

String _err(Object e) {
  if (e is TimeoutException) return '超时';
  if (e is SocketException) {
    final os = e.osError;
    final m = os?.message ?? e.message;
    final code = os?.errorCode;
    if (m.contains('refused') || code == 61 || code == 111 || code == 10061) return '被拒绝（端口没开或服务没运行）';
    if (m.contains('unreachable') || code == 51 || code == 101) return '网络不可达';
    if (m.contains('No route')) return '没有到这个地址的路由';
    if (m.contains('reset')) return '连接被重置（可能被网络设备拦截）';
    return m.isEmpty ? e.toString() : m;
  }
  if (e is HandshakeException || e is TlsException) return 'TLS 握手失败：${e.toString().replaceFirst(RegExp(r'^\w+Exception:\s*'), '')}';
  return e.toString();
}

Future<Diagnosis> diagnoseConnection(ServerAddr addr) async {
  final steps = <DiagStep>[];
  // 1. 域名解析
  List<InternetAddress> ips;
  final literal = InternetAddress.tryParse(addr.host);
  if (literal != null) {
    ips = [literal];
    steps.add(DiagStep('地址', true, '直接用 IP ${addr.host}'));
  } else {
    try {
      ips = await InternetAddress.lookup(addr.host).timeout(const Duration(seconds: 8));
      steps.add(DiagStep('域名解析', ips.isNotEmpty, ips.isEmpty ? '${addr.host} 没有解析到任何 IP' : '${addr.host} → ${ips.map((a) => a.address).join('、')}'));
    } catch (e) {
      steps.add(DiagStep('域名解析', false, '${addr.host} 解析失败（${_err(e)}）'));
      return Diagnosis(steps);
    }
    if (ips.isEmpty) return Diagnosis(steps);
  }
  // 2. 每个 IP 建 TCP 连接（最多试 4 个）
  InternetAddress? reachable;
  for (final ip in ips.take(4)) {
    final label = ip.type == InternetAddressType.IPv6 ? '[${ip.address}]:${addr.port}' : '${ip.address}:${addr.port}';
    final sw = Stopwatch()..start();
    try {
      final s = await Socket.connect(ip, addr.port, timeout: const Duration(seconds: 6));
      s.destroy();
      steps.add(DiagStep('连接 $label', true, '成功（${sw.elapsedMilliseconds} ms）'));
      reachable ??= ip;
    } catch (e) {
      steps.add(DiagStep('连接 $label', false, _err(e)));
    }
  }
  if (reachable == null) return Diagnosis(steps);
  // 3. TLS 握手与证书
  final fp = addr.fingerprint;
  String? got;
  try {
    final s = await SecureSocket.connect(
      addr.host,
      addr.port,
      timeout: const Duration(seconds: 8),
      onBadCertificate: (cert) {
        got = sha256Hex(cert.der);
        return fp != null && got == fp;
      },
    );
    final cert = s.peerCertificate;
    s.destroy();
    steps.add(DiagStep('证书', true, fp != null ? '指纹一致' : (cert == null ? '握手成功' : '系统信任的证书（${cert.issuer}）')));
  } catch (e) {
    final detail = fp != null && got != null && got != fp
        ? '证书指纹与地址里的不一致（服务器的是 sha256-$got）'
        : (fp == null && got != null ? '证书不受系统信任：地址里要带 #sha256- 指纹（服务器的是 sha256-$got）' : _err(e));
    steps.add(DiagStep('证书', false, detail));
  }
  return Diagnosis(steps);
}
