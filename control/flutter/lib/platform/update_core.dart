/// 检查更新的纯逻辑（docs/spec.md 10、docs/security.md 5），不碰平台与界面，单元测试直接测：
/// 版本比较、发布文件名解析（与 crates/limon-proto/src/release.rs 同一规则）、按平台挑安装包、
/// 解析 SHA256SUMS.txt、验 control 发布签名（Ed25519）、核对下载的安装包。
library;

import 'dart:convert';

import 'package:crypto/crypto.dart' as crypto;
import 'package:cryptography/cryptography.dart';

/// control 发布公钥（crates/limon-update/keys/control.pub，docs/signing.md），与旧客户端相同，永不更换
const controlReleasePublicKey = 'DAbPoTkCDBvnIDWaf7vFu5pWUD/ozKg9LQsSANfme2Q=';

/// 自动检查的间隔
const updateCheckInterval = Duration(hours: 6);

/// `a.b.c` 版本号：a 比 b 新。前缀 v 去掉，缺的段按 0，不是数字的段按 0。
bool versionNewer(String a, String b) {
  List<int> p(String s) => s.trim().replaceFirst(RegExp('^v'), '').split('.').map((x) => int.tryParse(x) ?? 0).toList();
  final x = p(a), y = p(b);
  for (var i = 0; i < (x.length > y.length ? x.length : y.length); i++) {
    final l = i < x.length ? x[i] : 0, r = i < y.length ? y[i] : 0;
    if (l != r) return l > r;
  }
  return false;
}

/// 解析出的发布文件名 `limon-<组件>-<版本>-<平台>[-<架构>].<后缀>`
class AssetName {
  final String component;
  final String version;
  final String os;
  final String arch;
  final String ext;
  const AssetName(this.component, this.version, this.os, this.arch, this.ext);

  @override
  String toString() => 'AssetName($component, $version, $os, $arch, $ext)';
}

const _exts = ['.tar.gz', '.zip', '.apk', '.ipa', '.dmg', '.deb', '.rpm', '.exe', '.msi', '.AppImage'];

/// 同 release.rs 的 parse_asset_name：不认的返回 null
AssetName? parseAssetName(String name) {
  if (!name.startsWith('limon-')) return null;
  var rest = name.substring(6);
  var i = rest.indexOf('-');
  if (i < 0) return null;
  final comp = rest.substring(0, i);
  if (!const ['server', 'worker', 'control'].contains(comp)) return null;
  rest = rest.substring(i + 1);
  i = rest.indexOf('-');
  if (i < 0) return null;
  final version = rest.substring(0, i);
  if (version.isEmpty || !RegExp(r'^[0-9]').hasMatch(version)) return null;
  rest = rest.substring(i + 1);
  String? stem, ext;
  for (final e in _exts) {
    if (rest.endsWith(e)) {
      stem = rest.substring(0, rest.length - e.length);
      ext = e.substring(1);
      break;
    }
  }
  if (stem == null || ext == null) return null;
  final j = stem.indexOf('-');
  return j < 0 ? AssetName(comp, version, stem, '', ext) : AssetName(comp, version, stem.substring(0, j), stem.substring(j + 1), ext);
}

/// 本机要哪种安装包
enum PackageKind {
  /// macOS：`limon-control-<v>-macos-universal.zip`（Limon.app）
  macApp,

  /// Windows：`limon-control-<v>-windows-x86_64.zip`（Limon 文件夹）
  windowsZip,

  /// Linux deb（装在 /usr/lib/limon）
  linuxDeb,

  /// Linux 免安装压缩包（解开后的 limon 文件夹）
  linuxTar,

  /// 安卓 APK
  androidApk,
}

/// 挑这台设备要的安装包（文件名里的组件必须是 control、版本必须是 [version]）
UpdateFile? pickAsset(List<UpdateFile> files, String version, PackageKind kind, {String arch = 'x86_64'}) {
  bool want(AssetName a) => switch (kind) {
        PackageKind.macApp => a.os == 'macos' && a.arch == 'universal' && a.ext == 'zip',
        // 只出 x86_64 版；ARM 的 Windows 用系统自带的转译运行
        PackageKind.windowsZip => a.os == 'windows' && a.arch == 'x86_64' && a.ext == 'zip',
        PackageKind.linuxDeb => a.os == 'linux' && a.arch == arch && a.ext == 'deb',
        PackageKind.linuxTar => a.os == 'linux' && a.arch == arch && a.ext == 'tar.gz',
        PackageKind.androidApk => a.os == 'android' && a.ext == 'apk',
      };
  for (final f in files) {
    final a = parseAssetName(f.name);
    if (a != null && a.component == 'control' && a.version == version && want(a)) return f;
  }
  return null;
}

/// `GET /api/update/latest` 里的一个文件
class UpdateFile {
  final String name;
  final int size;
  final String sha256;

  /// 服务器上的路径（/api/…），官网 / GitHub 的是完整 https 地址
  final String url;

  /// 主地址失败时的备用地址（官网文件 → GitHub 同一标签下的同名文件）
  final String fallback;
  const UpdateFile({required this.name, this.size = 0, this.sha256 = '', required this.url, this.fallback = ''});

  factory UpdateFile.fromJson(Map<String, dynamic> j) => UpdateFile(
        name: '${j['name'] ?? ''}',
        size: (j['size'] as num?)?.toInt() ?? 0,
        sha256: '${j['sha256'] ?? ''}',
        url: '${j['url'] ?? ''}',
      );
}

/// `GET /api/update/latest?component=control` 的返回：`{version, notes, files, sums_url, sig_url}`，没有新版本时 version 为空
class UpdateLatest {
  final String version;
  final String notes;
  final List<UpdateFile> files;
  final String sumsUrl;
  final String sigUrl;

  /// 官网 / GitHub 的签名清单与签名的备用地址
  final String sumsFallback;
  final String sigFallback;

  /// server（服务器镜像）/ portal（官网）/ github
  final String source;
  const UpdateLatest({this.version = '', this.notes = '', this.files = const [], this.sumsUrl = '', this.sigUrl = '', this.sumsFallback = '', this.sigFallback = '', this.source = 'server'});

  factory UpdateLatest.fromJson(Map<String, dynamic> j) => UpdateLatest(
        version: '${j['version'] ?? ''}',
        notes: '${j['notes'] ?? ''}'.trim(),
        files: [for (final f in (j['files'] as List? ?? const [])) if (f is Map<String, dynamic>) UpdateFile.fromJson(f)],
        sumsUrl: '${j['sums_url'] ?? ''}',
        sigUrl: '${j['sig_url'] ?? ''}',
      );
}

/// 解析 SHA256SUMS.txt：`<hex>  <文件名>` 每行一个，返回 文件名 → 小写 hex（同 limon-crypto 的 parse_sums）
Map<String, String> parseSums(String text) {
  final r = <String, String>{};
  for (final raw in const LineSplitter().convert(text)) {
    final l = raw.trim();
    final m = RegExp(r'^(\S+)\s+(.+)$').firstMatch(l);
    if (m == null) continue;
    final h = m.group(1)!;
    var n = m.group(2)!.trim();
    while (n.startsWith('*')) {
      n = n.substring(1);
    }
    if (h.length == 64 && n.isNotEmpty) r[n] = h.toLowerCase();
  }
  return r;
}

String sha256Hex(List<int> data) => crypto.sha256.convert(data).toString();

/// 验签名清单：签名是 base64 的 64 字节 Ed25519 签名，签的是整个 SHA256SUMS.txt 的字节。通过返回 true。
Future<bool> verifySums(List<int> sums, String signatureB64, {String publicKeyB64 = controlReleasePublicKey}) async {
  try {
    final sig = base64.decode(signatureB64.trim());
    final pub = base64.decode(publicKeyB64.trim());
    if (sig.length != 64 || pub.length != 32) return false;
    return await Ed25519().verify(sums, signature: Signature(sig, publicKey: SimplePublicKey(pub, type: KeyPairType.ed25519)));
  } catch (_) {
    return false;
  }
}

/// 核对一个下载好的安装包：签名清单验签通过、清单里有这个文件、文件名带新版本号、SHA-256 一致。
/// 通过返回 null，否则是给用户看的错误文字。
Future<String?> verifyPackage({
  required List<int> sums,
  required String signature,
  required String fileName,
  required String version,
  required List<int> file,
  String publicKeyB64 = controlReleasePublicKey,
}) async {
  if (!await verifySums(sums, signature, publicKeyB64: publicKeyB64)) return '发布签名不对，已拒绝这个更新';
  final want = parseSums(utf8.decode(sums, allowMalformed: true))[fileName];
  if (want == null) return '签名清单里没有 $fileName';
  if (!fileName.contains('-$version-')) return '安装包的版本号不对';
  if (sha256Hex(file) != want) return '下载的文件校验不对（SHA-256 不一致），请重试';
  return null;
}

// ---------------- 官网与 GitHub（同 crates/limon-update/src/source.rs） ----------------

/// 官网发布镜像
const defaultPortal = 'https://product.lemonit.cn/limon/releases/';
const githubRepo = 'LemonITCN/limon';
const githubApi = 'https://api.github.com/repos/$githubRepo/releases?per_page=30';
const githubDownload = 'https://github.com/$githubRepo/releases/download/';

/// control 发布签名的文件名
const controlSigName = 'SHA256SUMS.txt.control.sig';

/// 正式版版本号（带 - 的预发布版、解析不了的返回 null）
List<int>? _parseVersion(String v) {
  v = v.trim().replaceFirst(RegExp('^v'), '').split('+').first;
  if (v.isEmpty || v.contains('-')) return null;
  final r = <int>[];
  for (final p in v.split('.')) {
    if (p.isEmpty || p.length > 9 || !RegExp(r'^[0-9]+$').hasMatch(p)) return null;
    r.add(int.parse(p));
  }
  return r;
}

bool _safeName(String n) => n.isNotEmpty && !n.startsWith('.') && !n.contains('/') && !n.contains('\\');

String _enc(String s) => Uri.encodeComponent(s);

UpdateLatest _withSums(String version, String notes, List<UpdateFile> files, String source) {
  UpdateFile? f(String n) => files.where((x) => x.name == n).firstOrNull;
  final sums = f('SHA256SUMS.txt'), sig = f(controlSigName);
  return UpdateLatest(
    version: version,
    notes: notes.trim(),
    files: files,
    sumsUrl: sums?.url ?? '',
    sumsFallback: sums?.fallback ?? '',
    sigUrl: sig?.url ?? '',
    sigFallback: sig?.fallback ?? '',
    source: source,
  );
}

/// 解析官网 current.json（[base] 以 / 结尾）。预发布版、格式不对返回 null。
UpdateLatest? parsePortal(Map<String, dynamic> j, {String base = defaultPortal}) {
  final ver = '${j['version'] ?? ''}'.replaceFirst(RegExp('^v'), '');
  if (ver.isEmpty || ver.contains('/') || j['dir'] != '$ver/' || _parseVersion(ver) == null) return null;
  final tag = '${j['tag'] ?? ''}'.isEmpty ? 'v$ver' : '${j['tag']}';
  if (tag != 'v$ver') return null;
  final files = <UpdateFile>[
    for (final f in (j['files'] as List? ?? const []))
      if (f is Map && _safeName('${f['name'] ?? ''}'))
        UpdateFile(
          name: '${f['name']}',
          size: (f['size'] as num?)?.toInt() ?? 0,
          url: '$base${_enc(ver)}/${_enc('${f['name']}')}',
          fallback: '$githubDownload${_enc(tag)}/${_enc('${f['name']}')}',
        ),
  ];
  return _withSums(ver, '${j['notes'] ?? ''}', files, 'portal');
}

/// 从 GitHub 发布列表里取 v* 标签、版本最大的正式版。
UpdateLatest? parseGithub(List<dynamic> list) {
  Map? best;
  List<int>? bestV;
  for (final r in list) {
    if (r is! Map || r['draft'] == true || r['prerelease'] == true) continue;
    final tag = '${r['tag_name'] ?? ''}';
    final v = tag.startsWith('v') && !tag.contains('/') ? _parseVersion(tag) : null;
    if (v == null) continue;
    if (bestV != null && !versionNewer(tag, 'v${bestV.join('.')}')) continue;
    best = r;
    bestV = v;
  }
  if (best == null) return null;
  final files = <UpdateFile>[
    for (final a in (best['assets'] as List? ?? const []))
      if (a is Map && _safeName('${a['name'] ?? ''}') && '${a['browser_download_url'] ?? ''}'.startsWith('https://'))
        UpdateFile(name: '${a['name']}', size: (a['size'] as num?)?.toInt() ?? 0, url: '${a['browser_download_url']}'),
  ];
  return _withSums(bestV!.join('.'), '${best['body'] ?? ''}', files, 'github');
}

/// 合并官网与 GitHub：取新的；一样新用官网（补上 GitHub 有而官网没有的文件）。
/// GitHub 更新（官网还在同步）时文件先试官网同一版本目录，不行再走 GitHub。
UpdateLatest? mergePublic(UpdateLatest? portal, UpdateLatest? github, {String base = defaultPortal}) {
  if (portal == null && github == null) return null;
  if (github == null) return portal;
  if (portal == null || versionNewer(github.version, portal.version)) {
    final files = [for (final f in github.files) UpdateFile(name: f.name, size: f.size, url: '$base${_enc(github.version)}/${_enc(f.name)}', fallback: f.url)];
    return _withSums(github.version, github.notes, files, 'github');
  }
  if (versionNewer(portal.version, github.version)) return portal;
  final names = {for (final f in portal.files) f.name};
  return _withSums(portal.version, portal.notes.isEmpty ? github.notes : portal.notes, [...portal.files, ...github.files.where((f) => !names.contains(f.name))], 'portal');
}

/// 服务器与官网 / GitHub 的结果里取最新的；一样新时服务器优先。都没有返回 null。
UpdateLatest? pickNewest(UpdateLatest? server, UpdateLatest? public) {
  final s = server == null || server.version.isEmpty ? null : server;
  final p = public == null || public.version.isEmpty ? null : public;
  if (s == null) return p;
  if (p == null) return s;
  return versionNewer(p.version, s.version) ? p : s;
}
