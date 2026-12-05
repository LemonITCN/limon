import { Lucide } from '../theme/Lucide';
import { Schedule, WorkerInfo } from '../model/Types';

function pad(n: number): string {
  return n < 10 ? '0' + n : String(n);
}

function startOfDay(d: Date): number {
  return new Date(d.getFullYear(), d.getMonth(), d.getDate()).getTime();
}

/** 时间：今天 HH:mm，昨天「昨天 HH:mm」，今年 M月d日，更早 yyyy年M月d日（docs/ui.md 5）。 */
export function formatTime(ms: number): string {
  if (!ms) {
    return '';
  }
  const d = new Date(ms);
  const now = new Date();
  const today = startOfDay(now);
  const hm = pad(d.getHours()) + ':' + pad(d.getMinutes());
  if (ms >= today) {
    return hm;
  }
  if (ms >= today - 86400000) {
    return '昨天 ' + hm;
  }
  if (d.getFullYear() === now.getFullYear()) {
    return (d.getMonth() + 1) + '月' + d.getDate() + '日';
  }
  return d.getFullYear() + '年' + (d.getMonth() + 1) + '月' + d.getDate() + '日';
}

/** 带时分的完整时间（下次执行、执行记录用）。 */
export function formatDateTime(ms: number): string {
  if (!ms) {
    return '';
  }
  const d = new Date(ms);
  const now = new Date();
  const hm = pad(d.getHours()) + ':' + pad(d.getMinutes());
  const today = startOfDay(now);
  if (ms >= today && ms < today + 86400000) {
    return '今天 ' + hm;
  }
  if (ms >= today + 86400000 && ms < today + 2 * 86400000) {
    return '明天 ' + hm;
  }
  if (ms >= today - 86400000 && ms < today) {
    return '昨天 ' + hm;
  }
  if (d.getFullYear() === now.getFullYear()) {
    return (d.getMonth() + 1) + '月' + d.getDate() + '日 ' + hm;
  }
  return d.getFullYear() + '年' + (d.getMonth() + 1) + '月' + d.getDate() + '日 ' + hm;
}

/** 会话列表分组：今天 / 昨天 / 7 天内 / 更早。 */
export function dayGroup(ms: number): string {
  const today = startOfDay(new Date());
  if (ms >= today) {
    return '今天';
  }
  if (ms >= today - 86400000) {
    return '昨天';
  }
  if (ms >= today - 7 * 86400000) {
    return '7 天内';
  }
  return '更早';
}

export class PermissionOption {
  key: string;
  label: string;
  short: string;
  icon: string;

  constructor(key: string, label: string, short: string, icon: string) {
    this.key = key;
    this.label = label;
    this.short = short;
    this.icon = icon;
  }
}

export const PERMISSIONS: PermissionOption[] = [
  new PermissionOption('full', '完全信任', '信任', Lucide.zap),
  new PermissionOption('confirm', '危险操作需确认', '确认', Lucide.shieldCheck),
  new PermissionOption('readonly', '只读', '只读', Lucide.eye),
];

export function permissionOf(key: string): PermissionOption {
  for (const p of PERMISSIONS) {
    if (p.key === key) {
      return p;
    }
  }
  return PERMISSIONS[1];
}

export function osIcon(os: string): string {
  const o = os.toLowerCase();
  if (o.includes('mac') || o.includes('darwin')) {
    return Lucide.laptop;
  }
  if (o.includes('win')) {
    return Lucide.monitor;
  }
  return Lucide.server;
}

export function osLabel(os: string): string {
  const o = os.toLowerCase();
  if (o.includes('mac') || o.includes('darwin')) {
    return 'macOS';
  }
  if (o.includes('win')) {
    return 'Windows';
  }
  if (o.includes('linux')) {
    return 'Linux';
  }
  return os;
}

export function workerStatusText(w: WorkerInfo): string {
  if (w.online) {
    return '在线';
  }
  return w.last_seen ? '离线 · ' + formatTime(w.last_seen) : '离线';
}

/** 名字缩写（会话列表里引用的 worker）。 */
export function shortName(name: string): string {
  return name.length <= 6 ? name : name.substring(0, 6);
}

export function mcpStateText(state: string): string {
  switch (state) {
    case 'connected': return '已连接';
    case 'connecting': return '连接中';
    case 'error': return '出错';
    case 'disabled': return '已停用';
    case 'offline': return '离线';
    default: return state;
  }
}

// ---------------- 定时任务的计划 ----------------

const WEEK: string[] = ['日', '一', '二', '三', '四', '五', '六'];

/** 计划的自然语言描述（「每天 09:00」「每 30 分钟」「12 月 6 日 08:00 一次」）。 */
export function describeSchedule(s: Schedule): string {
  if (s.kind === 'interval') {
    const m = s.minutes ?? 0;
    if (m > 0 && m % 60 === 0) {
      return '每 ' + (m / 60) + ' 小时';
    }
    return '每 ' + m + ' 分钟';
  }
  if (s.kind === 'once') {
    const d = new Date(s.at ?? 0);
    return (d.getMonth() + 1) + ' 月 ' + d.getDate() + ' 日 ' + pad(d.getHours()) + ':' + pad(d.getMinutes()) + ' 一次';
  }
  const expr = (s.expr ?? '').trim();
  const f = expr.split(/\s+/);
  if (f.length === 5) {
    const min = f[0];
    const hour = f[1];
    const isNum = (x: string): boolean => /^\d+$/.test(x);
    if (isNum(min) && hour === '*' && f[2] === '*' && f[3] === '*' && f[4] === '*') {
      return '每小时第 ' + min + ' 分';
    }
    if (isNum(min) && isNum(hour) && f[2] === '*' && f[3] === '*') {
      const hm = pad(Number(hour)) + ':' + pad(Number(min));
      if (f[4] === '*') {
        return '每天 ' + hm;
      }
      if (/^[0-7](,[0-7])*$/.test(f[4])) {
        const days = f[4].split(',').map((x: string) => '周' + WEEK[Number(x) % 7]);
        return '每' + days.join('、') + ' ' + hm;
      }
    }
  }
  return 'Cron ' + expr;
}

// ---------------- Cron（5 段：分 时 日 月 周）下次执行时间 ----------------

function parseField(f: string, min: number, max: number): number[] | null {
  const out: number[] = [];
  for (const part of f.split(',')) {
    let step = 1;
    let range = part;
    const slash = part.indexOf('/');
    if (slash >= 0) {
      step = Number(part.substring(slash + 1));
      range = part.substring(0, slash);
      if (!(step > 0)) {
        return null;
      }
    }
    let lo = min;
    let hi = max;
    if (range !== '*') {
      const dash = range.indexOf('-');
      if (dash >= 0) {
        lo = Number(range.substring(0, dash));
        hi = Number(range.substring(dash + 1));
      } else {
        lo = Number(range);
        hi = slash >= 0 ? max : lo;
      }
    }
    if (isNaN(lo) || isNaN(hi) || lo < min || hi > max || lo > hi) {
      return null;
    }
    for (let v = lo; v <= hi; v += step) {
      out.push(v);
    }
  }
  return out;
}

/** 算 Cron 表达式接下来的 n 次执行时间（本地时区）；表达式不对返回 null。 */
export function cronNext(expr: string, n: number): number[] | null {
  const f = expr.trim().split(/\s+/);
  if (f.length !== 5) {
    return null;
  }
  const mins = parseField(f[0], 0, 59);
  const hours = parseField(f[1], 0, 23);
  const doms = parseField(f[2], 1, 31);
  const months = parseField(f[3], 1, 12);
  const dowsRaw = parseField(f[4], 0, 7);
  if (mins === null || hours === null || doms === null || months === null || dowsRaw === null) {
    return null;
  }
  const dows = dowsRaw.map((x: number) => x % 7);
  const domStar = f[2] === '*';
  const dowStar = f[4] === '*';
  const out: number[] = [];
  const d = new Date();
  d.setSeconds(0, 0);
  d.setMinutes(d.getMinutes() + 1);
  // 最多往后找两年
  const limit = d.getTime() + 2 * 366 * 86400000;
  while (out.length < n && d.getTime() < limit) {
    if (!months.includes(d.getMonth() + 1)) {
      d.setMonth(d.getMonth() + 1, 1);
      d.setHours(0, 0, 0, 0);
      continue;
    }
    const domOk = doms.includes(d.getDate());
    const dowOk = dows.includes(d.getDay());
    const dayOk = domStar && dowStar ? true : (domStar ? dowOk : (dowStar ? domOk : (domOk || dowOk)));
    if (!dayOk) {
      d.setDate(d.getDate() + 1);
      d.setHours(0, 0, 0, 0);
      continue;
    }
    if (!hours.includes(d.getHours())) {
      d.setHours(d.getHours() + 1, 0, 0, 0);
      continue;
    }
    if (!mins.includes(d.getMinutes())) {
      d.setMinutes(d.getMinutes() + 1, 0, 0);
      continue;
    }
    out.push(d.getTime());
    d.setMinutes(d.getMinutes() + 1, 0, 0);
  }
  return out;
}

export function formatBytes(n: number): string {
  if (n < 1024) {
    return n + ' B';
  }
  if (n < 1024 * 1024) {
    return (n / 1024).toFixed(1) + ' KB';
  }
  return (n / 1024 / 1024).toFixed(1) + ' MB';
}
