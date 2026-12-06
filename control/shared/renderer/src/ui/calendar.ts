// 日历与日程：月视图、周视图（时间轴）、日程列表；可前后翻页；选一天、选空闲时段、选一个事件。
// 手机布局下周视图改日程列表；要选时段时改为单日时间轴（日程列表里没法选时段）。
import type { Ctx, CalendarC, CalEvent } from './types'
import type { Kind } from './components'
import { esc, arr, md, color, submitBtn } from './util'
import { lucide } from './lucide'
import { dayNum, ymd, weekday, weekStart, monthStart, addMonths, today, fmtDate, fmtHM, parseDT, parseHM, cnDay, WEEK } from './dates'

type ViewKind = 'month' | 'week' | 'day' | 'agenda'

interface Ev { i: number; e: CalEvent; sd: number; sm: number; ed: number; em: number; allDay: boolean; color: string }

const HOUR_H = 44

function events(c: CalendarC): Ev[] {
  const out: Ev[] = []
  arr(c.events).slice(0, 500).forEach((e, i) => {
    const s = parseDT(e.start)
    if (!s) return
    const en = parseDT(e.end)
    const allDay = !!e.all_day || s.min == null
    let sd = s.day, sm = s.min ?? 0, ed: number, em: number
    if (allDay) {
      sm = 0
      ed = en && en.day >= sd ? en.day : sd
      em = 1440
    } else if (en && (en.day > sd || (en.day === sd && (en.min ?? 1440) > sm))) {
      ed = en.day
      em = en.min ?? 1440
    } else {
      ed = sd
      em = Math.min(1440, sm + 60)
    }
    out.push({ i, e, sd, sm, ed, em, allDay, color: color(e.color, 'blue') })
  })
  return out.sort((a, b) => a.sd - b.sd || Number(b.allDay) - Number(a.allDay) || a.sm - b.sm || a.i - b.i)
}

function baseView(c: CalendarC): 'month' | 'week' | 'agenda' {
  return c.view === 'week' || c.view === 'agenda' ? c.view : 'month'
}

function effView(c: CalendarC, ctx: Ctx): ViewKind {
  const v = baseView(c)
  if (v === 'week' && ctx.compact) return c.select === 'slot' ? 'day' : 'agenda'
  return v
}

function selMode(c: CalendarC, ctx: Ctx) {
  const s = c.select || 'none'
  return ctx.interactive && (s === 'day' || s === 'slot' || s === 'event') ? s : 'none'
}

function initialDay(c: CalendarC, ctx: Ctx, evs: Ev[]): number {
  const a = ctx.answered ? ctx.ui.answer || {} : null
  const fromAns = a ? parseDT(a.date || a.start) || (typeof a.event === 'number' ? evs.find(e => e.i === a.event) && { day: evs.find(e => e.i === a.event)!.sd } : null) : null
  if (fromAns) return fromAns.day
  const d = parseDT(c.date)
  if (d) return d.day
  if (evs.length) return evs[0].sd
  return today()
}

function cursor(c: CalendarC, ctx: Ctx, evs: Ev[]) {
  const p = parseDT(ctx.view.cursor)
  return p ? p.day : initialDay(c, ctx, evs)
}

/** 当前显示的日期范围 [from, to]（含）。 */
function range(c: CalendarC, ctx: Ctx, cur: number): [number, number] {
  const v = effView(c, ctx)
  if (v === 'day') return [cur, cur]
  if (v === 'week' || (v === 'agenda' && baseView(c) === 'week')) {
    const s = weekStart(cur)
    return [s, s + 6]
  }
  const s = monthStart(cur)
  return [s, addMonths(s, 1) - 1]
}

function periodTitle(c: CalendarC, ctx: Ctx, cur: number) {
  const v = effView(c, ctx)
  const [a, b] = range(c, ctx, cur)
  const A = ymd(a), B = ymd(b)
  if (v === 'day') return cnDay(a, true)
  if (b - a > 7) return `${A.y}年${A.m}月`
  if (A.y !== B.y) return `${A.y}年${A.m}月${A.d}日 – ${B.y}年${B.m}月${B.d}日`
  if (A.m !== B.m) return `${A.y}年${A.m}月${A.d}日 – ${B.m}月${B.d}日`
  return `${A.y}年${A.m}月${A.d}日 – ${B.d}日`
}

function timeText(e: Ev, day?: number) {
  if (e.allDay) return '全天'
  const s = day == null || day === e.sd ? fmtHM(e.sm) : '00:00'
  const t = day == null || day === e.ed ? fmtHM(e.em) : '24:00'
  return `${s}–${t}`
}

function onDay(evs: Ev[], d: number) {
  return evs.filter(e => e.sd <= d && e.ed >= d)
}

function selected(ctx: Ctx): any {
  return ctx.answered ? ctx.ui.answer || null : ctx.view.calSel
}

export function selText(c: CalendarC, v: any): string {
  if (!v) return ''
  if (v.date) { const p = parseDT(v.date); return p ? cnDay(p.day) : v.date }
  if (v.start) {
    const s = parseDT(v.start), e = parseDT(v.end)
    if (!s) return v.start
    return `${cnDay(s.day)} ${fmtHM(s.min ?? 0)}${e ? '–' + fmtHM(e.min ?? 0) : ''}`
  }
  if (typeof v.event === 'number') {
    const ev = events(c).find(x => x.i === v.event)
    return ev ? `${ev.e.title}（${cnDay(ev.sd)} ${timeText(ev)}）` : ''
  }
  return ''
}

function isSelEvent(sel: any, e: Ev) {
  return sel && typeof sel.event === 'number' && sel.event === e.i
}

// ---------------- 月视图 ----------------

function monthHtml(c: CalendarC, ctx: Ctx, evs: Ev[], cur: number) {
  const ms = monthStart(cur)
  const me = addMonths(ms, 1) - 1
  const gs = weekStart(ms)
  const weeks = Math.ceil((me - gs + 1) / 7)
  const td = today()
  const mode = selMode(c, ctx)
  const sel = selected(ctx)
  const selDay = sel && sel.date ? parseDT(sel.date)?.day : null
  const maxChips = ctx.compact ? 0 : 3
  const head = ['一', '二', '三', '四', '五', '六', '日'].map(w => `<div class="cm-wd">${w}</div>`).join('')
  let cells = ''
  for (let k = 0; k < weeks * 7; k++) {
    const d = gs + k
    const list = onDay(evs, d)
    const cls = ['cm-cell']
    if (d < ms || d > me) cls.push('out')
    if (d === td) cls.push('today')
    if (selDay === d) cls.push('sel')
    if (ctx.view.dayOpen === fmtDate(d)) cls.push('open')
    if (mode === 'day' && ctx.live) cls.push('pick')
    let chips = ''
    if (maxChips) {
      list.slice(0, maxChips).forEach(e => {
        chips += `<div class="cm-chip${e.allDay ? ' allday' : ''}${isSelEvent(sel, e) ? ' sel' : ''}" style="--c:${e.color}" data-ua="ev" data-i="${e.i}" data-d="${fmtDate(d)}">${e.allDay ? '' : `<span class="cm-t">${fmtHM(d === e.sd ? e.sm : 0)}</span>`}<span class="cm-n">${esc(e.e.title)}</span></div>`
      })
      if (list.length > maxChips) chips += `<div class="cm-more">还有 ${list.length - maxChips} 项</div>`
    } else if (list.length) {
      chips = `<div class="cm-dots">${list.slice(0, 4).map(e => `<span style="background:${e.color}"></span>`).join('')}</div>`
    }
    cells += `<div class="${cls.join(' ')}" data-ua="day" data-d="${fmtDate(d)}" role="button" tabindex="-1"><span class="cm-dn">${ymd(d).d}</span>${chips}</div>`
  }
  return `<div class="cal-month"><div class="cm-head">${head}</div><div class="cm-grid">${cells}</div></div>${dayPanel(c, ctx, evs)}`
}

/** 点开某一天后显示的当天日程。 */
function dayPanel(c: CalendarC, ctx: Ctx, evs: Ev[]) {
  const p = parseDT(ctx.view.dayOpen)
  if (!p) return ''
  const list = onDay(evs, p.day)
  return `<div class="cal-daypanel"><div class="cdp-head">${esc(cnDay(p.day))}<button class="icon-btn" data-ua="closeday" aria-label="收起">${lucide('x')}</button></div>${list.length ? `<div class="ag-list">${list.map(e => agendaRow(c, ctx, e, p.day)).join('')}</div>` : '<div class="cal-empty">没有安排</div>'}</div>`
}

// ---------------- 周视图 / 单日 ----------------

function layoutDay(segs: { e: Ev; s: number; t: number }[]) {
  // 重叠的事件分列排开
  const sorted = segs.slice().sort((a, b) => a.s - b.s || b.t - a.t)
  const out: { e: Ev; s: number; t: number; col: number; cols: number }[] = []
  let cluster: typeof out = []
  let colsEnd: number[] = []
  let clusterEnd = -1
  const flush = () => {
    const n = colsEnd.length
    cluster.forEach(x => (x.cols = n))
    cluster = []
    colsEnd = []
  }
  for (const g of sorted) {
    if (g.s >= clusterEnd) { flush(); clusterEnd = -1 }
    let col = colsEnd.findIndex(end => end <= g.s)
    if (col < 0) { col = colsEnd.length; colsEnd.push(g.t) } else colsEnd[col] = g.t
    const item = { ...g, col, cols: 1 }
    cluster.push(item)
    out.push(item)
    clusterEnd = Math.max(clusterEnd, g.t)
  }
  flush()
  return out
}

function timeBounds(c: CalendarC, evs: Ev[], from: number, to: number) {
  let ds = parseHM(c.day_start, 8 * 60), de = parseHM(c.day_end, 20 * 60)
  if (de <= ds) { ds = 8 * 60; de = 20 * 60 }
  for (const e of evs) {
    if (e.allDay || e.ed < from || e.sd > to) continue
    const s = e.sd < from ? 0 : e.sm
    const t = e.ed > to ? 1440 : e.em
    ds = Math.min(ds, Math.floor(s / 60) * 60)
    de = Math.max(de, Math.ceil(t / 60) * 60)
  }
  return [ds, Math.min(1440, de)]
}

function weekHtml(c: CalendarC, ctx: Ctx, evs: Ev[], cur: number, days: number) {
  const [from] = range(c, ctx, cur)
  const to = from + days - 1
  const [ds, de] = timeBounds(c, evs, from, to)
  const H = ((de - ds) / 60) * HOUR_H
  const y = (m: number) => ((m - ds) / 60) * HOUR_H
  const td = today()
  const mode = selMode(c, ctx)
  const sel = selected(ctx)
  const selDay = sel && sel.date ? parseDT(sel.date)?.day : null
  const selSlot = sel && sel.start ? { s: parseDT(sel.start), e: parseDT(sel.end) } : null

  let head = '<div class="cw-gut"></div>'
  let allday = '<div class="cw-gut cw-gl">全天</div>'
  let cols = ''
  let anyAllDay = false
  for (let k = 0; k < days; k++) {
    const d = from + k
    const cls = ['cw-dh']
    if (d === td) cls.push('today')
    if (selDay === d) cls.push('sel')
    if (mode === 'day' && ctx.live) cls.push('pick')
    head += `<div class="${cls.join(' ')}" data-ua="day" data-d="${fmtDate(d)}" role="button" tabindex="-1"><span class="cw-wd">${WEEK[weekday(d)]}</span><span class="cw-dn">${ymd(d).d}</span></div>`
    const list = onDay(evs, d)
    const ad = list.filter(e => e.allDay)
    if (ad.length) anyAllDay = true
    allday += `<div class="cw-adc">${ad.map(e => `<div class="cm-chip allday${isSelEvent(sel, e) ? ' sel' : ''}" style="--c:${e.color}" data-ua="ev" data-i="${e.i}" data-d="${fmtDate(d)}"><span class="cm-n">${esc(e.e.title)}</span></div>`).join('')}</div>`
    const segs = list.filter(e => !e.allDay).map(e => ({ e, s: Math.max(ds, d === e.sd ? e.sm : 0), t: Math.min(de, d === e.ed ? e.em : 1440) })).filter(g => g.t > g.s)
    const blocks = layoutDay(segs).map(g => {
      const top = y(g.s), h = Math.max(18, y(g.t) - y(g.s) - 2)
      const w = 100 / g.cols
      const short = h < 36
      return `<div class="cw-ev${isSelEvent(sel, g.e) ? ' sel' : ''}${short ? ' short' : ''}" style="--c:${g.e.color};top:${top}px;height:${h}px;left:calc(${w * g.col}% + 2px);width:calc(${w}% - 4px)" data-ua="ev" data-i="${g.e.i}" data-d="${fmtDate(d)}" title="${esc(g.e.e.title)}"><span class="cw-et">${esc(g.e.e.title)}</span>${short ? '' : `<span class="cw-em">${timeText(g.e, d)}${g.e.e.location ? ' · ' + esc(g.e.e.location) : ''}</span>`}</div>`
    }).join('')
    let slot = ''
    if (selSlot && selSlot.s && selSlot.s.day === d) {
      const s = selSlot.s.min ?? 0, t = selSlot.e?.min ?? s + (c.slot_minutes || 30)
      slot = `<div class="cw-slot" style="top:${y(s)}px;height:${Math.max(14, y(t) - y(s) - 1)}px">${fmtHM(s)}–${fmtHM(t)}</div>`
    }
    cols += `<div class="cw-col${d === td ? ' today' : ''}${mode === 'slot' && ctx.live ? ' pick' : ''}" data-ua="slot" data-d="${fmtDate(d)}" style="height:${H}px">${blocks}${slot}${mode === 'slot' && ctx.live ? '<div class="cw-ghost" hidden></div>' : ''}</div>`
  }
  let gut = ''
  for (let m = Math.ceil(ds / 60) * 60; m < de; m += 60) gut += `<div class="cw-hl" style="top:${y(m)}px"><span>${fmtHM(m)}</span></div>`
  const grid = `--days:${days}`
  return `<div class="cal-week${days === 1 ? ' one' : ''}" data-sk="w" data-ds="${ds}" data-de="${de}"><div class="cw-inner" style="${grid}">
    <div class="cw-row cw-heads">${head}</div>
    ${anyAllDay ? `<div class="cw-row cw-allday">${allday}</div>` : ''}
    <div class="cw-row cw-body"><div class="cw-gut cw-hours" style="height:${H}px">${gut}</div>${cols}</div>
  </div></div>${dayPanel(c, ctx, evs)}`
}

// ---------------- 日程列表 ----------------

function agendaRow(c: CalendarC, ctx: Ctx, e: Ev, d: number) {
  const sel = selected(ctx)
  const pick = selMode(c, ctx) === 'event' && ctx.live
  return `<div class="ag-ev${isSelEvent(sel, e) ? ' sel' : ''}${pick ? ' pick' : ''}" style="--c:${e.color}" data-ua="ev" data-i="${e.i}" data-d="${fmtDate(d)}"><span class="ag-time">${timeText(e, d)}</span><span class="ag-bar"></span><div class="ag-main"><div class="ag-title">${esc(e.e.title)}</div>${e.e.location ? `<div class="ag-loc">${lucide('map-pin')}${esc(e.e.location)}</div>` : ''}${e.e.description ? `<div class="ag-desc">${md(e.e.description)}</div>` : ''}</div>${isSelEvent(sel, e) ? `<span class="ag-check">${lucide('check')}</span>` : ''}</div>`
}

function agendaHtml(c: CalendarC, ctx: Ctx, evs: Ev[], cur: number) {
  const [from, to] = range(c, ctx, cur)
  const td = today()
  const mode = selMode(c, ctx)
  const sel = selected(ctx)
  const selDay = sel && sel.date ? parseDT(sel.date)?.day : null
  let out = ''
  for (let d = from; d <= to; d++) {
    const list = onDay(evs, d)
    if (!list.length && mode !== 'day') continue
    const cls = ['ag-day']
    if (selDay === d) cls.push('sel')
    out += `<div class="${cls.join(' ')}"><div class="ag-date${mode === 'day' && ctx.live ? ' pick' : ''}" data-ua="day" data-d="${fmtDate(d)}" role="button" tabindex="-1"><span class="ag-dn">${ymd(d).m}月${ymd(d).d}日</span><span class="ag-wd">${WEEK[weekday(d)]}</span>${d === td ? '<span class="ag-today">今天</span>' : ''}${selDay === d ? `<span class="ag-check">${lucide('check')}</span>` : ''}</div>${list.length ? `<div class="ag-list">${list.map(e => agendaRow(c, ctx, e, d)).join('')}</div>` : '<div class="cal-empty sm">没有安排</div>'}</div>`
  }
  return `<div class="cal-agenda">${out || '<div class="cal-empty">这段时间没有安排</div>'}</div>`
}

// ---------------- 组件 ----------------

export const calendar: Kind = {
  render(c: CalendarC, ctx) {
    const evs = events(c)
    const cur = cursor(c, ctx, evs)
    const v = effView(c, ctx)
    const nav = `<div class="cal-bar"><div class="cal-title">${esc(periodTitle(c, ctx, cur))}</div><div class="cal-nav"><button class="mini" data-ua="today">今天</button><button class="icon-btn" data-ua="nav" data-d="-1" aria-label="上一页">${lucide('chevron-left')}</button><button class="icon-btn" data-ua="nav" data-d="1" aria-label="下一页">${lucide('chevron-right')}</button></div></div>`
    let body = ''
    if (v === 'month') body = monthHtml(c, ctx, evs, cur)
    else if (v === 'week') body = weekHtml(c, ctx, evs, cur, 7)
    else if (v === 'day') body = weekHtml(c, ctx, evs, cur, 1)
    else body = agendaHtml(c, ctx, evs, cur)
    const mode = selMode(c, ctx)
    let foot = ''
    if (mode !== 'none' && (ctx.live || ctx.view.pending)) {
      const t = selText(c, ctx.view.calSel)
      const hint = t ? `已选：${esc(t)}` : mode === 'day' ? '点选一天' : mode === 'slot' ? '在时间轴上点选一个空闲时段' : '点选一个日程'
      foot = `<div class="ui-foot"><span class="ui-hint">${hint}</span>${submitBtn(c.submit_label || '确定', { pending: ctx.view.pending, disabled: !t })}</div>`
    }
    return `${nav}${body}${foot}`
  },
  act(ua, t, ctx, ev) {
    const c = ctx.ui.component as CalendarC
    const v = ctx.view
    const evs = events(c)
    const cur = cursor(c, ctx, evs)
    const mode = selMode(c, ctx)
    switch (ua) {
      case 'nav': {
        const d = Number(t.dataset.d)
        const view = effView(c, ctx)
        let n: number
        if (view === 'day') n = cur + d
        else if (view === 'week' || (view === 'agenda' && baseView(c) === 'week')) n = cur + 7 * d
        else n = addMonths(monthStart(cur), d)
        v.cursor = fmtDate(n)
        v.dayOpen = ''
        return 'r'
      }
      case 'today':
        v.cursor = fmtDate(today())
        v.dayOpen = ''
        return 'r'
      case 'closeday':
        v.dayOpen = ''
        return 'r'
      case 'day': {
        const ds = t.dataset.d || ''
        if (mode === 'day' && ctx.live) {
          v.calSel = { date: ds }
          v.error = ''
        }
        if (effView(c, ctx) === 'month') v.dayOpen = v.dayOpen === ds && mode !== 'day' ? '' : ds
        return 'r'
      }
      case 'ev': {
        const i = Number(t.dataset.i)
        if (mode === 'event' && ctx.live) {
          v.calSel = { event: i }
          v.error = ''
          return 'r'
        }
        const view = effView(c, ctx)
        if (view === 'agenda') return
        const ds = t.dataset.d || ''
        if (mode === 'day' && ctx.live) v.calSel = { date: ds }
        v.dayOpen = v.dayOpen === ds && mode !== 'day' ? '' : ds
        return 'r'
      }
      case 'slot': {
        if (mode !== 'slot' || !ctx.live) return
        const m = slotAt(t, ev as MouseEvent, c)
        if (m == null) return
        const day = parseDT(t.dataset.d)!.day
        const len = slotLen(c)
        const busy = evs.some(e => !e.allDay && e.sd <= day && e.ed >= day && (day === e.sd ? e.sm : 0) < m + len && (day === e.ed ? e.em : 1440) > m)
        if (busy) {
          v.error = '这个时段已有安排'
          return 'r'
        }
        v.error = ''
        v.calSel = { start: `${fmtDate(day)}T${fmtHM(m)}`, end: `${fmtDate(day)}T${fmtHM(m + len)}` }
        return 'r'
      }
      case 'submit':
        if (!v.calSel) return
        return { submit: v.calSel }
    }
  },
  after(root, ctx) {
    const c = ctx.ui.component as CalendarC
    // 选时段：鼠标悬停时预览这个时段
    root.querySelectorAll<HTMLElement>('.cw-col.pick').forEach(col => {
      const ghost = col.querySelector<HTMLElement>('.cw-ghost')
      if (!ghost) return
      col.addEventListener('pointermove', ev => {
        if (ev.pointerType !== 'mouse' || (ev.target as HTMLElement).closest('.cw-ev')) { ghost.hidden = true; return }
        const m = slotAt(col, ev, c)
        if (m == null) { ghost.hidden = true; return }
        const ds = Number(root.querySelector<HTMLElement>('.cal-week')?.dataset.ds || 0)
        ghost.style.top = ((m - ds) / 60) * HOUR_H + 'px'
        ghost.style.height = Math.max(12, (slotLen(c) / 60) * HOUR_H - 1) + 'px'
        ghost.textContent = `${fmtHM(m)}–${fmtHM(m + slotLen(c))}`
        ghost.hidden = false
      })
      col.addEventListener('pointerleave', () => (ghost.hidden = true))
    })
    void dayNum
  },
}

function slotLen(c: CalendarC) {
  const n = Number(c.slot_minutes)
  return n >= 5 && n <= 720 ? Math.round(n) : 30
}

function slotAt(col: HTMLElement, ev: MouseEvent, c: CalendarC): number | null {
  const wk = col.closest<HTMLElement>('.cal-week')
  if (!wk) return null
  const ds = Number(wk.dataset.ds), de = Number(wk.dataset.de)
  const r = col.getBoundingClientRect()
  const m = ds + ((ev.clientY - r.top) / HOUR_H) * 60
  const len = slotLen(c)
  const s = Math.floor((m - ds) / len) * len + ds
  if (s < ds || s + len > de) return null
  return s
}
