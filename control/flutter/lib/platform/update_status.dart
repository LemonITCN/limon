/// 在线更新的当前状态（设置「关于 → 软件更新」、更新对话框、设置入口的小红点都看它）。
library;

import 'package:flutter/foundation.dart';

enum UpdatePhase {
  /// 没在做事（可能是已是最新，也可能还没查过）
  idle,
  checking,

  /// 有新版本，还没下载
  available,
  downloading,

  /// 下载并核对好了，等「立即更新」（桌面）
  ready,
  installing,
  failed,
}

class UpdateStatus extends ChangeNotifier {
  UpdatePhase phase = UpdatePhase.idle;

  /// 新版本号与说明（没有新版本时为空）
  String version = '';
  String notes = '';

  /// 安装包大小（字节，服务器给的，0 表示不知道）
  int size = 0;
  int done = 0;
  int total = 0;
  String error = '';

  /// 安装中的步骤文字
  String step = '';

  /// 上次检查完成的时间
  DateTime? lastCheck;

  /// 这个平台能不能在应用里下载安装（iOS、鸿蒙只提示）
  bool installable = false;

  /// 有新版本（含下载中、已下载、失败可重试）——设置入口显示小红点
  bool get hasUpdate => version.isNotEmpty && phase != UpdatePhase.checking && phase != UpdatePhase.idle;

  double? get fraction => total > 0 ? (done / total).clamp(0.0, 1.0) : null;

  void set({UpdatePhase? phase, String? version, String? notes, int? size, int? done, int? total, String? error, String? step, DateTime? lastCheck, bool? installable}) {
    if (phase != null) this.phase = phase;
    if (version != null) this.version = version;
    if (notes != null) this.notes = notes;
    if (size != null) this.size = size;
    if (done != null) this.done = done;
    if (total != null) this.total = total;
    if (error != null) this.error = error;
    if (step != null) this.step = step;
    if (lastCheck != null) this.lastCheck = lastCheck;
    if (installable != null) this.installable = installable;
    notifyListeners();
  }
}

/// 字节数显示：12.3 MB
String fmtBytes(int n) {
  if (n <= 0) return '0 B';
  const units = ['B', 'KB', 'MB', 'GB'];
  var v = n.toDouble();
  var i = 0;
  while (v >= 1024 && i < units.length - 1) {
    v /= 1024;
    i++;
  }
  return i == 0 ? '$n B' : '${v.toStringAsFixed(v >= 100 ? 0 : 1)} ${units[i]}';
}
