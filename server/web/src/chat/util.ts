// 网页聊天的小工具：时间显示（docs/ui.md 5）、浏览器名、会话分组、定时任务计划的描述与 Cron 计算。
import dayjs from 'dayjs'
import type { Schedule, Session } from './api'

/** 今天 HH:mm；昨天「昨天 HH:mm」；今年 M月D日；更早 YYYY年M月D日 */
export function timeLabel(ms: number | null | undefined): string {
  if (!ms) return ''
  const d = dayjs(ms)
  const now = dayjs()
  if (d.isSame(now, 'day')) return d.format('HH:mm')
  if (d.isSame(now.subtract(1, 'day'), 'day')) return '昨天 ' + d.format('HH:mm')
  if (d.isSame(now, 'year')) return d.format('M月D日')
  return d.format('YYYY年M月D日')
}

export function timeFull(ms: number | null | undefined): string {
  if (!ms) return ''
  const d = dayjs(ms)
  return d.isSame(dayjs(), 'year') ? d.format('M月D日 HH:mm') : d.format('YYYY年M月D日 HH:mm')
}

/** 登录设备名：「Chrome · macOS」 */
export function deviceName(): string {
  const ua = navigator.userAgent
  let b = '浏览器'
  if (/Edg\//.test(ua)) b = 'Edge'
  else if (/OPR\//.test(ua)) b = 'Opera'
  else if (/Firefox\//.test(ua)) b = 'Firefox'
  else if (/Chrome\//.test(ua)) b = 'Chrome'
  else if (/Safari\//.test(ua)) b = 'Safari'
  let os = ''
  if (/iPhone|iPad|iPod/.test(ua)) os = 'iOS'
  else if (/Android/.test(ua)) os = 'Android'
  else if (/HarmonyOS|OpenHarmony/.test(ua)) os = 'HarmonyOS'
  else if (/Mac OS X|Macintosh/.test(ua)) os = 'macOS'
  else if (/Windows/.test(ua)) os = 'Windows'
  else if (/Linux/.test(ua)) os = 'Linux'
  return os ? `${b} · ${os}` : b
}

export const isMac = /Mac|iPhone|iPad/.test(navigator.platform || navigator.userAgent)

export interface SessionGroup {
  key: string
  label: string
  items: Session[]
}

/** 置顶 / 今天 / 昨天 / 7 天内 / 更早 */
export function groupSessions(list: Session[]): SessionGroup[] {
  const today = dayjs().startOf('day').valueOf()
  const yesterday = today - 86_400_000
  const week = today - 6 * 86_400_000
  const groups: SessionGroup[] = [
    { key: 'pinned', label: '置顶', items: [] },
    { key: 'today', label: '今天', items: [] },
    { key: 'yesterday', label: '昨天', items: [] },
    { key: 'week', label: '7 天内', items: [] },
    { key: 'older', label: '更早', items: [] },
  ]
  for (const s of list) {
    if (s.pinned) groups[0].items.push(s)
    else if (s.updated_at >= today) groups[1].items.push(s)
    else if (s.updated_at >= yesterday) groups[2].items.push(s)
    else if (s.updated_at >= week) groups[3].items.push(s)
    else groups[4].items.push(s)
  }
  return groups.filter((g) => g.items.length)
}

export function bytes(n: number): string {
  if (!n) return '0 B'
  const u = ['B', 'KB', 'MB', 'GB', 'TB']
  let i = 0
  let v = n
  while (v >= 1024 && i < u.length - 1) {
    v /= 1024
    i++
  }
  return `${v < 10 && i > 0 ? v.toFixed(1) : Math.round(v)} ${u[i]}`
}

// ---------------- 定时任务计划 ----------------

export type PlanKind = 'daily' | 'weekly' | 'hourly' | 'interval' | 'cron' | 'once'

export interface Plan {
  kind: PlanKind
  /** HH:mm（每天 / 每周） */
  time: string
  /** 每周：0=周日 … 6=周六 */
  days: number[]
  /** 每小时的第几分钟 */
  minute: number
  /** 间隔分钟 */
  every: number
  expr: string
  /** 一次：毫秒 */
  at: number
}

export const WEEKDAYS = ['周日', '周一', '周二', '周三', '周四', '周五', '周六']

export function defaultPlan(): Plan {
  return { kind: 'daily', time: '09:00', days: [1, 2, 3, 4, 5], minute: 0, every: 30, expr: '0 9 * * *', at: dayjs().add(1, 'hour').startOf('hour').valueOf() }
}

export function tz(): string {
  try {
    return Intl.DateTimeFormat().resolvedOptions().timeZone || ''
  } catch {
    return ''
  }
}

/** 编辑界面的计划 → 接口的 schedule */
export function planToSchedule(p: Plan): Schedule {
  const [h, m] = p.time.split(':').map((x) => parseInt(x, 10) || 0)
  switch (p.kind) {
    case 'daily':
      return { kind: 'cron', expr: `${m} ${h} * * *`, tz: tz() }
    case 'weekly':
      return { kind: 'cron', expr: `${m} ${h} * * ${[...p.days].sort().join(',') || '*'}`, tz: tz() }
    case 'hourly':
      return { kind: 'cron', expr: `${p.minute} * * * *`, tz: tz() }
    case 'interval':
      return { kind: 'interval', minutes: Math.max(1, Math.round(p.every)) }
    case 'cron':
      return { kind: 'cron', expr: p.expr.trim(), tz: tz() }
    case 'once':
      return { kind: 'once', at: p.at }
  }
}

const pad = (n: number) => String(n).padStart(2, '0')

/** 接口的 schedule → 编辑界面（认得出的 Cron 还原成每天 / 每周 / 每小时） */
export function scheduleToPlan(s: Schedule): Plan {
  const p = defaultPlan()
  if (s.kind === 'interval') return { ...p, kind: 'interval', every: s.minutes }
  if (s.kind === 'once') return { ...p, kind: 'once', at: s.at }
  const f = s.expr.trim().split(/\s+/)
  p.expr = s.expr
  if (f.length === 5 && /^\d+$/.test(f[0]) && f[2] === '*' && f[3] === '*') {
    if (f[1] === '*' && f[4] === '*') return { ...p, kind: 'hourly', minute: +f[0] }
    if (/^\d+$/.test(f[1])) {
      const time = `${pad(+f[1])}:${pad(+f[0])}`
      if (f[4] === '*') return { ...p, kind: 'daily', time }
      if (/^[0-7](,[0-7])*$/.test(f[4])) return { ...p, kind: 'weekly', time, days: [...new Set(f[4].split(',').map((d) => +d % 7))] }
    }
  }
  return { ...p, kind: 'cron' }
}

/** 计划的自然语言描述：「每天 09:00」「每 30 分钟」「12月6日 08:00 一次」 */
export function describeSchedule(s: Schedule): string {
  const p = scheduleToPlan(s)
  switch (p.kind) {
    case 'daily':
      return `每天 ${p.time}`
    case 'weekly':
      return p.days.length === 7 ? `每天 ${p.time}` : `每${[...p.days].sort().map((d) => WEEKDAYS[d].slice(1)).join('、')} ${p.time}`.replace(/^每/, '每周')
    case 'hourly':
      return `每小时第 ${p.minute} 分`
    case 'interval':
      return p.every % 60 === 0 ? `每 ${p.every / 60} 小时` : `每 ${p.every} 分钟`
    case 'once':
      return `${timeFull(p.at)} 一次`
    case 'cron':
      return `Cron ${p.expr}`
  }
}

// ---- Cron（5 段：分 时 日 月 星期），按浏览器本地时区计算下几次 ----

function parseField(f: string, min: number, max: number): Set<number> | null {
  const out = new Set<number>()
  for (const part of f.split(',')) {
    const m = part.match(/^(\*|\d+(?:-\d+)?)(?:\/(\d+))?$/)
    if (!m) return null
    let lo = min
    let hi = max
    if (m[1] !== '*') {
      const [a, b] = m[1].split('-').map(Number)
      lo = a
      hi = b ?? (m[2] ? max : a)
    }
    const step = m[2] ? Number(m[2]) : 1
    if (lo < min || hi > max || lo > hi || step < 1) return null
    for (let v = lo; v <= hi; v += step) out.add(v)
  }
  return out
}

export function cronNext(expr: string, count = 3, from = Date.now()): number[] | null {
  const f = expr.trim().split(/\s+/)
  if (f.length !== 5) return null
  const mi = parseField(f[0], 0, 59)
  const hr = parseField(f[1], 0, 23)
  const dom = parseField(f[2], 1, 31)
  const mon = parseField(f[3], 1, 12)
  const dowRaw = parseField(f[4], 0, 7)
  if (!mi || !hr || !dom || !mon || !dowRaw) return null
  const dow = new Set([...dowRaw].map((d) => d % 7))
  const domAny = f[2] === '*'
  const dowAny = f[4] === '*'
  const out: number[] = []
  const d = new Date(from)
  d.setSeconds(0, 0)
  d.setMinutes(d.getMinutes() + 1)
  const limit = from + 366 * 86_400_000 * 2
  while (out.length < count && d.getTime() < limit) {
    if (!mon.has(d.getMonth() + 1)) {
      d.setMonth(d.getMonth() + 1, 1)
      d.setHours(0, 0, 0, 0)
      continue
    }
    const dayOk = domAny && dowAny ? true : domAny ? dow.has(d.getDay()) : dowAny ? dom.has(d.getDate()) : dom.has(d.getDate()) || dow.has(d.getDay())
    if (!dayOk) {
      d.setDate(d.getDate() + 1)
      d.setHours(0, 0, 0, 0)
      continue
    }
    if (!hr.has(d.getHours())) {
      d.setHours(d.getHours() + 1, 0, 0, 0)
      continue
    }
    if (!mi.has(d.getMinutes())) {
      d.setMinutes(d.getMinutes() + 1, 0, 0)
      continue
    }
    out.push(d.getTime())
    d.setMinutes(d.getMinutes() + 1, 0, 0)
  }
  return out
}

