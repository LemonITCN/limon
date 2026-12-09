// 检查更新的纯逻辑：版本比较、发布文件名解析（与 crates/limon-proto/src/release.rs 同一组用例）、挑安装包、
// SHA256SUMS.txt 解析、Ed25519 验签（测试密钥 + RFC 8032 测试向量）、安装包核对。
import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:limon/platform/update_core.dart';
import 'package:limon/platform/update_install.dart' show linuxIsDeb;

List<int> _hex(String s) => [for (var i = 0; i < s.length; i += 2) int.parse(s.substring(i, i + 2), radix: 16)];

void main() {
  test('版本比较', () {
    expect(versionNewer('0.1.10', '0.1.9'), isTrue);
    expect(versionNewer('0.1.9', '0.1.9'), isFalse);
    expect(versionNewer('0.1.9', '0.1.10'), isFalse);
    expect(versionNewer('v0.2.0', '0.1.99'), isTrue);
    expect(versionNewer('0.1.1', '0.1'), isTrue);
    expect(versionNewer('0.1', '0.1.0'), isFalse);
    expect(versionNewer('1.0.0', '0.9.9'), isTrue);
  });

  test('文件名解析同 release.rs', () {
    final a = parseAssetName('limon-worker-0.1.12-linux-x86_64.tar.gz')!;
    expect([a.component, a.version, a.os, a.arch, a.ext], ['worker', '0.1.12', 'linux', 'x86_64', 'tar.gz']);
    final b = parseAssetName('limon-control-0.1.3-android.apk')!;
    expect([b.component, b.os, b.arch, b.ext], ['control', 'android', '', 'apk']);
    final c = parseAssetName('limon-control-0.1.12-macos-universal.zip')!;
    expect([c.os, c.arch, c.ext], ['macos', 'universal', 'zip']);
    final d = parseAssetName('limon-worker-0.1.12-linux_headless-aarch64.tar.gz')!;
    expect([d.os, d.arch], ['linux_headless', 'aarch64']);
    expect(parseAssetName('Limon-Worker-App-0.1.8-macos.zip'), isNull);
    expect(parseAssetName('limon-agent-0.1.8-macos.zip'), isNull);
    expect(parseAssetName('limon-control-x1-macos.zip'), isNull);
    expect(parseAssetName('limon-control-0.1.8-macos.txt'), isNull);
    expect(parseAssetName('SHA256SUMS.txt'), isNull);
  });

  test('按平台挑安装包', () {
    const v = '0.1.9';
    final files = [
      for (final n in [
        'limon-control-$v-macos-universal.zip',
        'limon-control-$v-windows-x86_64.zip',
        'limon-control-$v-linux-x86_64.deb',
        'limon-control-$v-linux-x86_64.tar.gz',
        'limon-control-$v-linux-aarch64.deb',
        'limon-control-$v-android.apk',
        'limon-worker-$v-macos-universal.tar.gz',
        'limon-control-0.1.8-macos-universal.zip',
      ])
        UpdateFile(name: n, url: '/api/update/files/$v/$n'),
    ];
    expect(pickAsset(files, v, PackageKind.macApp)?.name, 'limon-control-$v-macos-universal.zip');
    expect(pickAsset(files, v, PackageKind.windowsZip)?.name, 'limon-control-$v-windows-x86_64.zip');
    expect(pickAsset(files, v, PackageKind.linuxDeb)?.name, 'limon-control-$v-linux-x86_64.deb');
    expect(pickAsset(files, v, PackageKind.linuxDeb, arch: 'aarch64')?.name, 'limon-control-$v-linux-aarch64.deb');
    expect(pickAsset(files, v, PackageKind.linuxTar)?.name, 'limon-control-$v-linux-x86_64.tar.gz');
    expect(pickAsset(files, v, PackageKind.linuxTar, arch: 'aarch64'), isNull);
    expect(pickAsset(files, v, PackageKind.androidApk)?.name, 'limon-control-$v-android.apk');
    // 版本号对不上的不要
    expect(pickAsset(files, '0.1.10', PackageKind.macApp), isNull);
    expect(linuxIsDeb('/usr/lib/limon/limon'), isTrue);
    expect(linuxIsDeb('/home/a/limon/limon'), isFalse);
  });

  test('服务器返回解析', () {
    final l = UpdateLatest.fromJson(jsonDecode(
        '{"version":"0.1.9","notes":" 修复 \\n","files":[{"name":"limon-control-0.1.9-android.apk","size":12,"sha256":"ab","url":"/u"}],"sums_url":"/s","sig_url":"/g"}') as Map<String, dynamic>);
    expect([l.version, l.notes, l.files.single.name, l.files.single.size, l.sumsUrl, l.sigUrl], ['0.1.9', '修复', 'limon-control-0.1.9-android.apk', 12, '/s', '/g']);
    expect(UpdateLatest.fromJson({'version': null}).version, '');
  });

  test('SHA256SUMS.txt 解析', () {
    final h = 'A' * 64;
    final m = parseSums('$h  limon-control-0.1.9-android.apk\n${'b' * 64} *limon-server-0.1.9-macos-universal.tar.gz\r\nbad line\n${'c' * 63}  short\n');
    expect(m, {'limon-control-0.1.9-android.apk': 'a' * 64, 'limon-server-0.1.9-macos-universal.tar.gz': 'b' * 64});
  });

  test('Ed25519：RFC 8032 测试向量 1', () async {
    final pub = base64.encode(_hex('d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a'));
    final sig = base64.encode(_hex('e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e065224901555fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b'));
    expect(await verifySums(const [], sig, publicKeyB64: pub), isTrue);
    expect(await verifySums(const [0], sig, publicKeyB64: pub), isFalse);
  });

  test('验签与安装包核对（测试密钥）', () async {
    final algo = Ed25519();
    final kp = await algo.newKeyPairFromSeed(List.generate(32, (i) => i));
    final pub = base64.encode((await kp.extractPublicKey()).bytes);
    const name = 'limon-control-0.1.9-macos-universal.zip';
    final pkg = utf8.encode('这是安装包');
    final sums = utf8.encode('${sha256Hex(pkg)}  $name\n${'0' * 64}  limon-control-0.1.9-android.apk\n');
    final sig = base64.encode((await algo.sign(sums, keyPair: kp)).bytes);

    expect(await verifySums(sums, sig, publicKeyB64: pub), isTrue);
    expect(await verifySums(sums, '$sig\n', publicKeyB64: pub), isTrue);
    // 正式公钥验不过测试密钥签的
    expect(await verifySums(sums, sig), isFalse);
    expect(await verifySums(sums, 'not base64!', publicKeyB64: pub), isFalse);
    expect(await verifySums([...sums, 10], sig, publicKeyB64: pub), isFalse);

    Future<String?> v({List<int>? s, String? g, String n = name, String ver = '0.1.9', List<int>? f}) =>
        verifyPackage(sums: s ?? sums, signature: g ?? sig, fileName: n, version: ver, file: f ?? pkg, publicKeyB64: pub);
    expect(await v(), isNull);
    expect(await v(g: base64.encode(List.filled(64, 1))), contains('发布签名不对'));
    expect(await v(n: 'limon-control-0.1.9-windows-x86_64.zip'), contains('签名清单里没有'));
    expect(await v(ver: '0.1.10'), contains('版本号不对'));
    expect(await v(f: utf8.encode('被改过的安装包')), contains('校验不对'));
  });

  test('正式公钥格式', () {
    expect(base64.decode(controlReleasePublicKey).length, 32);
  });
}
