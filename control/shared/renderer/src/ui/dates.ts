// 日期计算（不依赖第三方库）。一律按「本地日期 + 分钟」处理，不带时区；
// 日期用「自 1970-01-01 起的天数」表示，避开夏令时与时区换算。

export const WEEK = ['周日', '周一', '周二', '周三', '周四', '周五', '周六']

export function dayNum(y: number, m: number, d: number) {
  return Math.round(Date.UTC(y, m - 1, d) / 86400000)
}

export function ymd(n: number): { y: number; m: number; d: number } {
  const t = new Date(n * 86400000)
  return { y: t.getUTCFullYear(), m: t.getUTCMonth() + 1, d: t.getUTCDate() }
}

/** 0 = 周日 */
export function weekday(n: number) {
  return (((n + 4) % 7) + 7) % 7
}

/** 本周一 */
export function weekStart(n: number) {
  return n - ((weekday(n) + 6) % 7)
}

export function monthStart(n: number) {
  const { y, m } = ymd(n)
  return dayNum(y, m, 1)
}

export function addMonths(n: number, k: number) {
  const { y, m, d } = ymd(n)
  const idx = y * 12 + (m - 1) + k
  const ny = Math.floor(idx / 12), nm = (idx % 12) + 1
  const last = ymd(dayNum(ny, nm + 1, 1) - 1).d
  return dayNum(ny, nm, Math.min(d, last))
}

export function today() {
  const t = new Date()
  return dayNum(t.getFullYear(), t.getMonth() + 1, t.getDate())
}

const pad = (v: number) => String(v).padStart(2, '0')

export function fmtDate(n: number) {
  const { y, m, d } = ymd(n)
  return `${y}-${pad(m)}-${pad(d)}`
}

export function fmtHM(min: number) {
  const h = Math.floor(min / 60), mm = min % 60
  return `${pad(h)}:${pad(mm)}`
}

/** 解析 YYYY-MM-DD 或 YYYY-MM-DDTHH:MM；失败返回 null。min 没有时刻时为 null。 */
export function parseDT(s: string | undefined): { day: number; min: number | null } | null {
  if (!s || typeof s !== 'string') return null
  const m = /^(\d{4})-(\d{1,2})-(\d{1,2})(?:[T ](\d{1,2}):(\d{2}))?/.exec(s.trim())
  if (!m) return null
  const day = dayNum(+m[1], +m[2], +m[3])
  if (!isFinite(day)) return null
  return { day, min: m[4] != null ? +m[4] * 60 + +m[5] : null }
}

export function parseHM(s: string | undefined, def: number) {
  const m = s ? /^(\d{1,2}):(\d{2})$/.exec(s.trim()) : null
  return m ? Math.min(24 * 60, +m[1] * 60 + +m[2]) : def
}

/** 12月9日（周三） */
export function cnDay(n: number, withYear = false) {
  const { y, m, d } = ymd(n)
  return `${withYear ? y + '年' : ''}${m}月${d}日（${WEEK[weekday(n)]}）`
}

/** 表格、时间线里的日期时间显示：同年省略年份。 */
export function fmtDTShort(s: string): string {
  const p = parseDT(s)
  if (!p) return s
  const { y, m, d } = ymd(p.day)
  const thisYear = new Date().getFullYear()
  const date = y === thisYear ? `${m}月${d}日` : `${y}年${m}月${d}日`
  return p.min == null ? date : `${date} ${fmtHM(p.min)}`
}

export function fmtDTFull(s: string): string {
  const p = parseDT(s)
  if (!p) return s
  return p.min == null ? fmtDate(p.day) : `${fmtDate(p.day)} ${fmtHM(p.min)}`
}
