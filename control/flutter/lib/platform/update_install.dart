/// 按平台装新版本（docs/spec.md 10）：安装包已经验过签名与 SHA-256，这里只负责换掉正在运行的程序并重新打开。
///
/// - macOS：解开 Limon.app，复制到同目录的临时名后两次改名整包替换（同 worker 的 install_mac_app），等本进程退出后 `open` 新的。
/// - Windows：解开 Limon 文件夹，程序目录里的文件逐个换（已有的先改名 *.old，运行中的 exe / dll 能改名不能覆盖，下次启动删掉），再打开新的 Limon.exe。
/// - Linux：deb（装在 /usr/lib/limon）用 pkexec 弹系统密码框交给 apt-get / dpkg 装；免安装压缩包解开后整目录替换。
/// - 安卓：APK 交给系统安装器（原生部分在 MainActivity 的 limon/update 通道）。
/// 程序目录没有写权限（Program Files、只读的 DMG、macOS 的「App 转移」路径）时不硬换：新版本放进「下载」文件夹并打开所在位置，让用户手动替换。
library;

import 'dart:async';
import 'dart:ffi' show Abi;
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import 'ohos.dart';
import 'update_core.dart';

/// 装的结果
sealed class InstallResult {
  const InstallResult();
}

/// 已换好，马上退出由新版本接手
class InstallRestart extends InstallResult {
  const InstallRestart();
}

/// 没法自动换：新版本放在 [path]（已打开所在位置），请用户手动替换
class InstallManual extends InstallResult {
  final String path;
  final String message;
  const InstallManual(this.path, this.message);
}

/// 交给了系统（安卓安装器）；[message] 非空时提示用户
class InstallHandedOff extends InstallResult {
  final String? message;
  const InstallHandedOff([this.message]);
}

/// 用户在系统密码框点了取消
class InstallCancelled extends InstallResult {
  const InstallCancelled();
}

class InstallError implements Exception {
  final String message;
  const InstallError(this.message);
  @override
  String toString() => message;
}

/// 这台设备要哪种安装包；不能在应用里升级的平台（iOS、鸿蒙、网页）返回 null
PackageKind? currentPackageKind() {
  if (kIsWeb) return null;
  if (Platform.isMacOS) return PackageKind.macApp;
  if (Platform.isWindows) return PackageKind.windowsZip;
  if (Platform.isAndroid) return PackageKind.androidApk;
  if (Platform.isLinux) return linuxIsDeb(Platform.resolvedExecutable) ? PackageKind.linuxDeb : PackageKind.linuxTar;
  return null;
}

/// deb 装在 /usr/lib/limon（/usr/bin/limon 是指向它的链接）
bool linuxIsDeb(String exe) => exe.startsWith('/usr/lib/limon/');

/// 请求服务器 `/api/update/latest` 时带的参数（服务器按组件返回全部文件，这些参数只是说明来源）
String latestQuery() {
  final kind = currentPackageKind();
  final (os, arch, format) = switch (kind) {
    PackageKind.macApp => ('macos', 'universal', 'zip'),
    PackageKind.windowsZip => ('windows', 'x86_64', 'zip'),
    PackageKind.linuxDeb => ('linux', linuxArch(), 'deb'),
    PackageKind.linuxTar => ('linux', linuxArch(), 'tar.gz'),
    PackageKind.androidApk => ('android', '', 'apk'),
    null => (platformOsName, '', ''),
  };
  return '/api/update/latest?component=control&os=$os&arch=$arch&format=$format';
}

String linuxArch() => Abi.current() == Abi.linuxArm64 ? 'aarch64' : 'x86_64';

/// 启动时清掉 Windows 上次升级留下的 *.old（运行中的文件改名后留下的）
Future<void> cleanupOldFiles() async {
  if (kIsWeb || !Platform.isWindows) return;
  try {
    final dir = File(Platform.resolvedExecutable).parent;
    await for (final e in dir.list(recursive: true, followLinks: false)) {
      if (e is File && RegExp(r'\.old(-\d+)?$').hasMatch(e.path)) {
        try {
          await e.delete();
        } catch (_) {}
      }
    }
  } catch (_) {}
}

/// 装 [fileName]（内容 [data]，已验签）。返回 [InstallRestart] 时调用方应马上退出（[restartAfterExit] 已安排好重开）。
Future<InstallResult> installPackage(PackageKind kind, String fileName, Uint8List data) async {
  final work = await Directory.systemTemp.createTemp('limon-update-');
  final pkg = File('${work.path}${Platform.pathSeparator}$fileName');
  await pkg.writeAsBytes(data, flush: true);
  return switch (kind) {
    PackageKind.macApp => _installMac(work, pkg),
    PackageKind.windowsZip => _installWindows(work, pkg),
    PackageKind.linuxDeb => _installDeb(pkg),
    PackageKind.linuxTar => _installLinuxTar(work, pkg),
    PackageKind.androidApk => _installApk(fileName, data),
  };
}

// ---------------- macOS ----------------

/// 正在运行的 .app（…/Limon.app/Contents/MacOS/Limon → …/Limon.app）
String? _runningMacApp() {
  final exe = Platform.resolvedExecutable;
  final i = exe.lastIndexOf('.app/Contents/MacOS/');
  return i < 0 ? null : exe.substring(0, i + 4);
}

Future<InstallResult> _installMac(Directory work, File zip) async {
  final out = Directory('${work.path}/app');
  final r = await Process.run('/usr/bin/ditto', ['-x', '-k', zip.path, out.path]);
  if (r.exitCode != 0) throw InstallError('解压安装包失败：${'${r.stderr}'.trim()}');
  final newApp = out.listSync().whereType<Directory>().where((d) => d.path.endsWith('.app')).firstOrNull;
  if (newApp == null) throw const InstallError('安装包里没有 Limon.app');
  final running = _runningMacApp();
  if (kDebugMode || running == null) {
    return _manual(zip, '新版本已下载并校验。解压后把 Limon 拖进「应用程序」文件夹替换旧版本。');
  }
  // 在只读的 DMG 里、被系统「App 转移」到随机路径时，装到「应用程序」文件夹
  final app = (running.contains('/AppTranslocation/') || running.startsWith('/Volumes/')) ? '/Applications/Limon.app' : running;
  final parent = Directory(app).parent.path;
  final name = app.substring(parent.length + 1);
  final tmpNew = '$parent/.$name.new';
  final tmpOld = '$parent/.$name.old';
  // 先复制到同目录的临时名，再两次改名整包替换；失败时换回旧的。没有写权限时整段交给管理员授权执行
  const script = r"""
set -e
app="$1"; new="$2"; tmpNew="$3"; tmpOld="$4"; owner="$5"
rm -rf "$tmpNew" "$tmpOld"
/usr/bin/ditto "$new" "$tmpNew"
[ -n "$owner" ] && chown -R "$owner" "$tmpNew" || true
if [ -e "$app" ]; then mv "$app" "$tmpOld"; fi
if ! mv "$tmpNew" "$app"; then [ -e "$tmpOld" ] && mv "$tmpOld" "$app"; rm -rf "$tmpNew"; exit 1; fi
rm -rf "$tmpOld"
""";
  final writable = await _writable(Directory(parent)) && (!await Directory(app).exists() || await _writable(Directory(app)));
  ProcessResult res;
  if (writable) {
    res = await Process.run('/bin/sh', ['-c', script, 'sh', app, newApp.path, tmpNew, tmpOld, '']);
  } else {
    // 系统的管理员授权框（输密码或触控 ID），和 LemonGalaxy 一样
    final user = Platform.environment['USER'] ?? '';
    String q(String v) => "'${v.replaceAll("'", r"'\''")}'";
    final cmd = ['/bin/sh', '-c', q(script), 'sh', q(app), q(newApp.path), q(tmpNew), q(tmpOld), q(user)].join(' ');
    final as = 'do shell script "${cmd.replaceAll(r'\', r'\\').replaceAll('"', r'\"')}" with prompt "Limon 要安装新版本" with administrator privileges';
    res = await Process.run('/usr/bin/osascript', ['-e', as]);
    if (res.exitCode != 0 && '${res.stderr}'.contains('-128')) {
      return _manual(zip, '已取消授权。新版本已下载并校验，可以稍后再装，或解压后手动替换。');
    }
  }
  if (res.exitCode != 0) {
    return _manual(zip, '替换 Limon 失败（${'${res.stderr}'.trim()}）。新版本已下载并校验，请手动替换。');
  }
  await _rmrf(work.path);
  // 等本进程退出后再打开新版本（同一个包名的 App 正在运行时 open 只会把它切到前台）
  await Process.start('/bin/sh', ['-c', 'while kill -0 $pid 2>/dev/null; do sleep 0.2; done; /usr/bin/open "\$1"', 'sh', app], mode: ProcessStartMode.detached);
  return const InstallRestart();
}

// ---------------- Windows ----------------

Future<InstallResult> _installWindows(Directory work, File zip) async {
  final out = Directory('${work.path}\\app');
  await out.create(recursive: true);
  await _unzipWindows(zip, out);
  final exe = await _findFile(out, 'limon.exe');
  if (exe == null) throw const InstallError('安装包里没有 Limon.exe');
  final from = exe.parent;
  final to = File(Platform.resolvedExecutable).parent;
  if (kDebugMode) {
    final keep = await _keepDir(from);
    return InstallManual(keep, '新版本已下载并校验，已打开它所在的文件夹，请关闭 Limon 后用里面的文件替换。');
  }
  if (!await _writable(to)) return _installWindowsElevated(from, to);
  await _replaceTree(from, to);
  final newExe = await _findFile(to, 'limon.exe', recursive: false) ?? File(Platform.resolvedExecutable);
  await _rmrf(work.path);
  await Process.start(newExe.path, const [], mode: ProcessStartMode.detached, workingDirectory: to.path);
  return const InstallRestart();
}

/// 程序目录（如 Program Files）不能直接写：弹 UAC 授权，由管理员权限的 PowerShell 等本进程退出后复制新文件并重开
Future<InstallResult> _installWindowsElevated(Directory from, Directory to) async {
  final keep = await _keepDir(from);
  final ps1 = File('${(await Directory.systemTemp.createTemp('limon-install-')).path}\\install.ps1');
  String q(String v) => "'${v.replaceAll("'", "''")}'";
  await ps1.writeAsString('''
\$ErrorActionPreference = 'Stop'
try { Wait-Process -Id $pid -Timeout 60 -ErrorAction SilentlyContinue } catch {}
Start-Sleep -Milliseconds 300
Copy-Item -Path (Join-Path ${q(keep)} '*') -Destination ${q(to.path)} -Recurse -Force
Start-Process -FilePath (Join-Path ${q(to.path)} 'Limon.exe') -WorkingDirectory ${q(to.path)}
''');
  final r = await Process.run('powershell.exe', [
    '-NoProfile',
    '-NonInteractive',
    '-Command',
    "Start-Process powershell.exe -Verb RunAs -WindowStyle Hidden -ArgumentList '-NoProfile','-ExecutionPolicy','Bypass','-File',${q('"${ps1.path}"')}",
  ]);
  if (r.exitCode != 0) {
    return InstallManual(keep, '没有得到管理员授权。新版本已下载并校验，已打开它所在的文件夹，可以关闭 Limon 后用里面的文件替换 ${to.path} 里的文件。');
  }
  return const InstallRestart();
}

/// Windows 10 起自带 tar（bsdtar，能解 zip）；没有时用 PowerShell 的 Expand-Archive
Future<void> _unzipWindows(File zip, Directory out) async {
  var r = await Process.run('tar', ['-xf', zip.path, '-C', out.path]);
  if (r.exitCode == 0) return;
  String q(String s) => "'${s.replaceAll("'", "''")}'";
  r = await Process.run('powershell.exe', ['-NoProfile', '-NonInteractive', '-Command', 'Expand-Archive -LiteralPath ${q(zip.path)} -DestinationPath ${q(out.path)} -Force']);
  if (r.exitCode != 0) throw InstallError('解压安装包失败：${'${r.stderr}'.trim()}');
}

/// 把 [from] 里的文件逐个换到 [to]：已有的先改名 *.old，失败时换回旧文件
Future<void> _replaceTree(Directory from, Directory to) async {
  final done = <(File, File?)>[];
  try {
    await for (final e in from.list(recursive: true, followLinks: false)) {
      if (e is! File) continue;
      final rel = e.path.substring(from.path.length + 1);
      final dest = File('${to.path}${Platform.pathSeparator}$rel');
      await dest.parent.create(recursive: true);
      File? old;
      if (await dest.exists()) {
        var o = File('${dest.path}.old');
        if (await o.exists()) {
          try {
            await o.delete();
          } catch (_) {
            o = File('${dest.path}.old-${DateTime.now().millisecondsSinceEpoch}');
          }
        }
        await dest.rename(o.path);
        old = o;
      }
      done.add((dest, old));
      await e.copy(dest.path);
    }
  } catch (e) {
    for (final (dest, old) in done.reversed) {
      try {
        if (await dest.exists()) await dest.delete();
        if (old != null) await old.rename(dest.path);
      } catch (_) {}
    }
    throw InstallError('替换程序文件失败：$e');
  }
}

// ---------------- Linux ----------------

Future<InstallResult> _installDeb(File deb) async {
  // pkexec 以 root 运行，安装包要放在 root 读得到的地方（临时目录就行）
  final apt = File('/usr/bin/apt-get').existsSync();
  final args = apt ? ['apt-get', 'install', '-y', '--allow-downgrades', deb.path] : ['dpkg', '-i', deb.path];
  final r = await Process.run('pkexec', args);
  // 126：用户取消或没有授权；127：认证失败
  if (r.exitCode == 126 || r.exitCode == 127) return const InstallCancelled();
  if (r.exitCode != 0) {
    final err = '${r.stderr}'.trim().split('\n').where((l) => l.trim().isNotEmpty).lastOrNull ?? '';
    throw InstallError('安装失败${err.isEmpty ? '' : '：$err'}');
  }
  await _rmrf(deb.parent.path);
  await _startAfterExit('/usr/bin/limon');
  return const InstallRestart();
}

Future<InstallResult> _installLinuxTar(Directory work, File tgz) async {
  final dir = File(Platform.resolvedExecutable).parent; // 免安装包解开后的 limon 文件夹
  final parent = dir.parent;
  if (kDebugMode || !await _writable(parent) || !await _writable(dir)) {
    return _manual(tgz, '程序所在的文件夹 ${dir.path} 不能直接写入。新版本已下载并校验，请解压后替换。');
  }
  // 解到同一个父目录下（改名不能跨文件系统）
  final name = dir.path.substring(parent.path.length + 1);
  final tmp = Directory('${parent.path}/.$name.new');
  final old = Directory('${parent.path}/.$name.old');
  await _rmrf(tmp.path);
  await _rmrf(old.path);
  await tmp.create();
  final r = await Process.run('tar', ['-xzf', tgz.path, '-C', tmp.path]);
  if (r.exitCode != 0) {
    await _rmrf(tmp.path);
    throw InstallError('解压安装包失败：${'${r.stderr}'.trim()}');
  }
  final exe = await _findFile(tmp, 'limon');
  if (exe == null) {
    await _rmrf(tmp.path);
    throw const InstallError('安装包里没有 limon');
  }
  final newDir = exe.parent;
  try {
    await dir.rename(old.path);
    await newDir.rename(dir.path);
  } catch (e) {
    if (!await dir.exists() && await old.exists()) await old.rename(dir.path);
    await _rmrf(tmp.path);
    throw InstallError('替换程序文件夹失败：$e');
  }
  await _rmrf(tmp.path);
  await _rmrf(old.path);
  await _rmrf(work.path);
  await _startAfterExit('${dir.path}/limon');
  return const InstallRestart();
}

/// 等本进程退出后再启动新版本（Linux）
Future<void> _startAfterExit(String exe) =>
    Process.start('/bin/sh', ['-c', 'while kill -0 $pid 2>/dev/null; do sleep 0.2; done; exec "\$1"', 'sh', exe], mode: ProcessStartMode.detached);

// ---------------- 安卓 ----------------

const _channel = MethodChannel('limon/update');

Future<InstallResult> _installApk(String fileName, Uint8List data) async {
  final dir = Directory('${(await getTemporaryDirectory()).path}/updates');
  await _rmrf(dir.path);
  await dir.create(recursive: true);
  final f = File('${dir.path}/$fileName');
  await f.writeAsBytes(data, flush: true);
  final r = await _channel.invokeMethod<String>('installApk', {'path': f.path});
  return switch (r) {
    'need_permission' => const InstallHandedOff('请允许 Limon 安装应用，然后回来再点一次「下载并安装」'),
    _ => const InstallHandedOff(),
  };
}

// ---------------- 工具 ----------------

Future<bool> _writable(Directory d) async {
  final probe = File('${d.path}${Platform.pathSeparator}.limon-write-test');
  try {
    await probe.writeAsString('');
    await probe.delete();
    return true;
  } catch (_) {
    return false;
  }
}

Future<void> _rmrf(String path) async {
  try {
    final t = FileSystemEntity.typeSync(path, followLinks: false);
    if (t == FileSystemEntityType.directory) {
      await Directory(path).delete(recursive: true);
    } else if (t != FileSystemEntityType.notFound) {
      await File(path).delete();
    }
  } catch (_) {}
}

Future<File?> _findFile(Directory d, String name, {bool recursive = true}) async {
  await for (final e in d.list(recursive: recursive, followLinks: false)) {
    if (e is File) {
      final base = e.path.split(RegExp(r'[\\/]')).last;
      if (Platform.isWindows ? base.toLowerCase() == name.toLowerCase() : base == name) return e;
    }
  }
  return null;
}

/// 「下载」文件夹（没有就用临时目录）
Future<Directory> _downloads() async {
  try {
    final d = await getDownloadsDirectory();
    if (d != null) return d;
  } catch (_) {}
  return Directory.systemTemp;
}

/// 安装包放进「下载」文件夹并在文件管理器里选中
Future<InstallResult> _manual(File pkg, String message) async {
  final dest = File('${(await _downloads()).path}${Platform.pathSeparator}${pkg.uri.pathSegments.last}');
  await pkg.copy(dest.path);
  await _rmrf(pkg.parent.path);
  await reveal(dest.path);
  return InstallManual(dest.path, message);
}

/// 解开的文件夹（Windows 手动替换用）挪到 %LOCALAPPDATA%\Limon\updates 下保存并打开
Future<String> _keepDir(Directory from) async {
  final base = Platform.environment['LOCALAPPDATA'] ?? Directory.systemTemp.path;
  final dest = Directory('$base\\Limon\\updates');
  await _rmrf(dest.path);
  await dest.create(recursive: true);
  final target = '${dest.path}\\Limon';
  final r = await Process.run('robocopy', [from.path, target, '/E', '/NFL', '/NDL', '/NJH', '/NJS']);
  // robocopy 0~7 都算成功
  if (r.exitCode > 7) throw InstallError('保存新版本失败：${'${r.stdout}'.trim()}');
  await Process.start('explorer.exe', [target], mode: ProcessStartMode.detached);
  return target;
}

/// 在文件管理器里显示
Future<void> reveal(String path) async {
  try {
    if (Platform.isMacOS) {
      await Process.run('/usr/bin/open', ['-R', path]);
    } else if (Platform.isWindows) {
      await Process.start('explorer.exe', ['/select,', path], mode: ProcessStartMode.detached);
    } else if (Platform.isLinux) {
      await Process.start('xdg-open', [File(path).parent.path], mode: ProcessStartMode.detached);
    }
  } catch (_) {}
}
