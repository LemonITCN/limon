// 数据表：排序、过滤、分页、单选 / 多选行。排序、过滤、翻页在作答后仍可用。
import type { Ctx, TableC, Column } from './types'
import type { Kind } from './components'
import { esc, arr, num, fmtNum, color, isUrl, submitBtn } from './util'
import { lucide } from './lucide'
import { fmtDTFull, parseDT } from './dates'

function cols(c: TableC): Column[] {
  return arr(c.columns).slice(0, 20)
}
function rows(c: TableC) {
  return arr(c.rows).slice(0, 500)
}

function pctValue(n: number) {
  // 0–1 之间的小数按比例理解（0.125 → 12.5%），其余按百分数本身（12.5 → 12.5%）
  return Math.abs(n) <= 1 && !Number.isInteger(n) ? n * 100 : n
}

export function cellText(v: any, col: Column): string {
  if (v == null) return ''
  switch (col.kind) {
    case 'number': { const n = num(v); return n == null ? String(v) : fmtNum(n) }
    case 'percent': { const n = num(v); return n == null ? String(v) : `${pctValue(n).toLocaleString('zh-CN', { maximumFractionDigits: 1 })}%` }
    case 'date':
    case 'datetime': return typeof v === 'string' ? fmtDTFull(v) : String(v)
    case 'link': return typeof v === 'object' ? String(v.label || v.url || '') : String(v)
    case 'tag': return typeof v === 'object' ? String(v.label || '') : String(v)
    default: return typeof v === 'object' ? JSON.stringify(v) : String(v)
  }
}

function cellHtml(v: any, col: Column): string {
  if (v == null || v === '') return '<span class="muted">—</span>'
  if (col.kind === 'link') {
    const url = typeof v === 'object' ? v.url : v
    const label = typeof v === 'object' ? v.label || v.url : v
    return isUrl(url) ? `<a href="#" data-link="${esc(url)}">${esc(label)}</a>` : esc(label)
  }
  if (col.kind === 'tag') {
    const label = typeof v === 'object' ? v.label : v
    const c = typeof v === 'object' ? v.color : ''
    return `<span class="tag" style="--c:${color(c, 'gray')}">${esc(label)}</span>`
  }
  return esc(cellText(v, col))
}

function sortValue(v: any, col: Column): number | string | null {
  if (v == null || v === '') return null
  switch (col.kind) {
    case 'number':
    case 'percent': return num(v)
    case 'date':
    case 'datetime': { const p = typeof v === 'string' ? parseDT(v) : null; return p ? p.day * 1440 + (p.min || 0) : String(v) }
    default: return cellText(v, col)
  }
}

const collator = typeof Intl !== 'undefined' ? new Intl.Collator('zh-CN', { numeric: true, sensitivity: 'base' }) : null

/** 过滤、排序后的原始行序号。 */
function visible(c: TableC, ctx: Ctx): number[] {
  const cs = cols(c), rs = rows(c)
  let idx = rs.map((_, i) => i)
  const q = ctx.view.filter.trim().toLowerCase()
  if (q) idx = idx.filter(i => cs.some(col => cellText(rs[i][col.key], col).toLowerCase().includes(q)))
  const sk = ctx.view.sortKey, dir = ctx.view.sortDir
  const col = cs.find(x => x.key === sk)
  if (col && dir) {
    idx.sort((a, b) => {
      const va = sortValue(rs[a][col.key], col), vb = sortValue(rs[b][col.key], col)
      if (va == null && vb == null) return a - b
      if (va == null) return 1
      if (vb == null) return -1
      let r = typeof va === 'number' && typeof vb === 'number' ? va - vb : collator ? collator.compare(String(va), String(vb)) : String(va).localeCompare(String(vb))
      if (r === 0) r = a - b
      else r *= dir
      return r
    })
  }
  return idx
}

function pageSize(c: TableC) {
  const n = num(c.page_size)
  return n && n > 0 ? Math.min(200, Math.max(3, Math.round(n))) : 20
}

function selMode(c: TableC, ctx: Ctx) {
  const m = c.select || 'none'
  return ctx.interactive && (m === 'single' || m === 'multiple') ? m : 'none'
}

function selected(ctx: Ctx): number[] {
  return ctx.answered ? arr((ctx.ui.answer || {}).rows).map(Number) : ctx.view.rows
}

function mainHtml(c: TableC, ctx: Ctx): string {
  const cs = cols(c), rs = rows(c)
  const mode = selMode(c, ctx)
  const sel = selected(ctx)
  const vis = visible(c, ctx)
  const ps = pageSize(c)
  const pages = Math.max(1, Math.ceil(vis.length / ps))
  if (ctx.view.page >= pages) ctx.view.page = pages - 1
  const page = ctx.view.page
  const shown = vis.slice(page * ps, page * ps + ps)
  const sortable = c.sortable !== false
  const canPick = mode !== 'none' && ctx.live

  const align = (col: Column) => col.align || (col.kind === 'number' || col.kind === 'percent' ? 'right' : 'left')
  let head = ''
  if (mode === 'multiple') {
    const all = vis.length > 0 && vis.every(i => sel.includes(i))
    const some = !all && vis.some(i => sel.includes(i))
    head += `<th class="sel-col">${canPick ? `<button class="opt-mark box${all ? ' on' : some ? ' some' : ''}" data-ua="all" aria-label="全选">${all ? lucide('check') : some ? lucide('minus') : ''}</button>` : ''}</th>`
  } else if (mode === 'single') head += '<th class="sel-col"></th>'
  head += cs.map(col => {
    const label = esc(col.label || col.key)
    const a = align(col)
    if (!sortable) return `<th class="a-${a}">${label}</th>`
    const on = ctx.view.sortKey === col.key && ctx.view.sortDir !== 0
    const ic = on ? lucide(ctx.view.sortDir === 1 ? 'arrow-up' : 'arrow-down') : lucide('chevrons-up-down')
    return `<th class="a-${a}${on ? ' sorted' : ''}"><button class="th-btn" data-ua="sort" data-k="${esc(col.key)}">${label}<span class="sort-ic">${ic}</span></button></th>`
  }).join('')

  const body = shown.map(i => {
    const on = sel.includes(i)
    const r = rs[i] || {}
    let tds = ''
    if (mode === 'multiple') tds += `<td class="sel-col"><span class="opt-mark box${on ? ' on' : ''}">${on ? lucide('check') : ''}</span></td>`
    else if (mode === 'single') tds += `<td class="sel-col"><span class="opt-mark radio${on ? ' on' : ''}">${on ? lucide('check') : ''}</span></td>`
    tds += cs.map(col => `<td class="a-${align(col)}${col.kind === 'number' || col.kind === 'percent' ? ' num' : ''}">${cellHtml(r[col.key], col)}</td>`).join('')
    return `<tr class="${on ? 'on' : ''}${canPick ? ' pick' : ''}"${canPick ? ` data-ua="row" data-i="${i}"` : ''}>${tds}</tr>`
  }).join('')
  const empty = !shown.length ? `<tr><td class="tbl-empty" colspan="${cs.length + (mode !== 'none' ? 1 : 0)}">${ctx.view.filter ? '没有匹配的行' : '没有数据'}</td></tr>` : ''

  const pager = pages > 1
    ? `<div class="pager"><button class="icon-btn" data-ua="page" data-d="-1"${page <= 0 ? ' disabled' : ''} aria-label="上一页">${lucide('chevron-left')}</button><span class="pager-n">${page + 1} / ${pages}</span><button class="icon-btn" data-ua="page" data-d="1"${page >= pages - 1 ? ' disabled' : ''} aria-label="下一页">${lucide('chevron-right')}</button></div>`
    : ''
  const count = ctx.view.filter ? `${vis.length} / ${rs.length} 行` : `${rs.length} 行`
  let foot = `<div class="tbl-foot"><span class="ui-hint">${count}${mode !== 'none' && sel.length ? `<span class="dot-sep">·</span>已选 ${sel.length} 行` : ''}</span>${pager}`
  if (mode !== 'none' && (ctx.live || ctx.view.pending)) foot += submitBtn(c.submit_label || '确定', { pending: ctx.view.pending })
  foot += '</div>'
  return `<div class="tbl-scroll" data-sk="t"><table class="tbl"><thead><tr>${head}</tr></thead><tbody>${body}${empty}</tbody></table></div>${foot}`
}

export const table: Kind = {
  render(c: TableC, ctx) {
    const filterable = c.filterable ?? rows(c).length > pageSize(c)
    const bar = filterable
      ? `<div class="tbl-bar"><label class="search">${lucide('search')}<input class="inp" type="search" data-f="filter" placeholder="搜索" value="${esc(ctx.view.filter)}"></label></div>`
      : ''
    return `${bar}<div class="tbl-main">${mainHtml(c, ctx)}</div>`
  },
  input(t, ctx, ev) {
    if (t.dataset.f !== 'filter') return
    if ((ev as InputEvent).isComposing) return
    ctx.view.filter = (t as HTMLInputElement).value
    ctx.view.page = 0
    // 只刷新表格本身，不动搜索框（保住焦点与输入法状态）
    const main = t.closest('.ui')?.querySelector<HTMLElement>('.tbl-main')
    if (main) main.innerHTML = mainHtml(ctx.ui.component as TableC, ctx)
  },
  act(ua, t, ctx) {
    const c = ctx.ui.component as TableC
    const v = ctx.view
    switch (ua) {
      case 'sort': {
        const k = t.dataset.k || ''
        if (v.sortKey !== k) { v.sortKey = k; v.sortDir = 1 }
        else v.sortDir = v.sortDir === 1 ? -1 : v.sortDir === -1 ? 0 : 1
        v.page = 0
        return 'r'
      }
      case 'page':
        v.page = Math.max(0, v.page + Number(t.dataset.d || 0))
        return 'r'
      case 'row': {
        if (!ctx.live) return
        const i = Number(t.dataset.i)
        if (selMode(c, ctx) === 'single') v.rows = v.rows[0] === i ? [] : [i]
        else {
          const k = v.rows.indexOf(i)
          k >= 0 ? v.rows.splice(k, 1) : v.rows.push(i)
        }
        v.error = ''
        return 'r'
      }
      case 'all': {
        if (!ctx.live) return
        const vis = visible(c, ctx)
        const all = vis.every(i => v.rows.includes(i))
        v.rows = all ? v.rows.filter(i => !vis.includes(i)) : Array.from(new Set(v.rows.concat(vis)))
        return 'r'
      }
      case 'submit':
        if (!v.rows.length) { v.error = '请至少选一行'; return 'r' }
        return { submit: { rows: v.rows.slice().sort((a, b) => a - b) } }
    }
  },
}
