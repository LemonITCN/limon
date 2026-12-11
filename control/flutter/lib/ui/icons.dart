/// 界面用到的图标（Lucide 线条图标，不用 Material 图标与 emoji）。统一从这里取，便于替换。
library;

import 'package:flutter/widgets.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

abstract final class LIcons {
  static const chat = LucideIcons.messagesSquare;
  static const worker = LucideIcons.monitor;
  static const task = LucideIcons.calendarClock;
  static const bell = LucideIcons.bell;
  static const settings = LucideIcons.settings;
  static const newChat = LucideIcons.squarePen;
  static const sidebar = LucideIcons.panelLeft;
  static const sessionSettings = LucideIcons.slidersHorizontal;
  static const more = LucideIcons.ellipsis;
  static const pin = LucideIcons.pin;
  static const unpin = LucideIcons.pinOff;
  static const rename = LucideIcons.pencil;
  static const delete = LucideIcons.trash2;
  static const info = LucideIcons.info;
  static const alert = LucideIcons.circleAlert;
  static const warning = LucideIcons.triangleAlert;
  static const retry = LucideIcons.rotateCcw;
  static const logout = LucideIcons.logOut;
  static const lock = LucideIcons.lockKeyhole;
  static const user = LucideIcons.user;
  static const key = LucideIcons.keyRound;
  static const server = LucideIcons.server;
  static const sun = LucideIcons.sun;
  static const moon = LucideIcons.moon;
  static const system = LucideIcons.sunMoon;
  static const bot = LucideIcons.bot;
  static const check = LucideIcons.check;
  static const close = LucideIcons.x;
  static const plus = LucideIcons.plus;
  static const send = LucideIcons.arrowUp;
  static const stop = LucideIcons.square;
  static const attach = LucideIcons.paperclip;
  static const file = LucideIcons.file;
  static const fileText = LucideIcons.fileText;
  static const folder = LucideIcons.folder;
  static const image = LucideIcons.image;
  static const copy = LucideIcons.copy;
  static const clock = LucideIcons.clock;
  static const history = LucideIcons.history;
  static const chevronDown = LucideIcons.chevronDown;
  static const chevronUp = LucideIcons.chevronUp;
  static const chevronRight = LucideIcons.chevronRight;
  static const chevronLeft = LucideIcons.chevronLeft;
  static const back = LucideIcons.arrowLeft;
  static const arrowDown = LucideIcons.arrowDown;
  static const sparkles = LucideIcons.sparkles;
  static const brain = LucideIcons.brain;
  static const steps = LucideIcons.listChecks;
  static const shield = LucideIcons.shieldCheck;
  static const zap = LucideIcons.zap;
  static const zapOff = LucideIcons.zapOff;
  static const eye = LucideIcons.eye;
  static const globe = LucideIcons.globe;
  static const refresh = LucideIcons.refreshCw;
  static const loader = LucideIcons.loaderCircle;
  static const laptop = LucideIcons.laptop;
  static const cpu = LucideIcons.cpu;
  static const puzzle = LucideIcons.puzzle;
  static const link = LucideIcons.link;
  static const scan = LucideIcons.scanLine;
  static const qr = LucideIcons.qrCode;

  /// 工具调用卡片的图标（与旧渲染器 TOOL_ICONS 一致）
  static IconData tool(String name) => switch (name) {
        'run_command' => LucideIcons.terminal,
        'read_file' => LucideIcons.file,
        'write_file' || 'edit_file' => LucideIcons.filePen,
        'list_dir' => LucideIcons.folder,
        'search_files' => LucideIcons.search,
        'move_path' => LucideIcons.move,
        'delete_path' => LucideIcons.trash2,
        'list_displays' || 'list_workers' => LucideIcons.monitor,
        'screenshot' => LucideIcons.camera,
        'mouse' => LucideIcons.mouse,
        'keyboard' => LucideIcons.keyboard,
        'open' => LucideIcons.externalLink,
        'clipboard_read' || 'clipboard_write' => LucideIcons.clipboard,
        'system_info' => LucideIcons.cpu,
        'list_processes' => LucideIcons.activity,
        'kill_process' => LucideIcons.x,
        'wait' => LucideIcons.clock,
        'web_fetch' || 'web_search' => LucideIcons.globe,
        'generate_image' => LucideIcons.image,
        'use_worker' => LucideIcons.link,
        'upload_to_worker' => LucideIcons.upload,
        _ => LucideIcons.puzzle,
      };

  /// 权限档位图标
  static IconData permission(String p) => switch (p) {
        'confirm' => LucideIcons.shieldCheck,
        'readonly' => LucideIcons.eye,
        _ => LucideIcons.zap,
      };
}

/// 工具名的中文说明（与旧渲染器 TOOL_TITLES 一致）
String toolTitle(String name) {
  const titles = {
    'run_command': '执行命令',
    'read_file': '读取文件',
    'write_file': '写入文件',
    'edit_file': '修改文件',
    'list_dir': '列出目录',
    'search_files': '搜索文件',
    'move_path': '移动文件',
    'delete_path': '删除',
    'list_displays': '列出显示器',
    'screenshot': '截屏',
    'mouse': '操作鼠标',
    'keyboard': '键盘输入',
    'open': '打开',
    'clipboard_read': '读取剪贴板',
    'clipboard_write': '写入剪贴板',
    'system_info': '查看系统信息',
    'list_processes': '查看进程',
    'kill_process': '结束进程',
    'wait': '等待',
    'web_fetch': '抓取网页',
    'web_search': '联网搜索',
    'generate_image': '画图',
    'list_workers': '列出电脑',
    'use_worker': '引用电脑',
    'upload_to_worker': '发送文件到电脑',
  };
  final t = titles[name];
  if (t != null) return t;
  if (name.startsWith('mcp__') || name.startsWith('wmcp__')) {
    final parts = name.split('__');
    return '插件 · ${parts.length > 2 ? parts.sublist(2).join('__') : name}';
  }
  return name;
}
