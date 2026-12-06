// 交互组件（docs/ui-components.md）的挂载与交互。
//
// 对话列表每次整体重画（main.ts 的 render 用 innerHTML），组件不能跟着重建，否则会丢掉输入、焦点、
// 表格排序翻页与日历查看的周期。做法：列表里只放一个占位 <div data-ui-slot>，每个组件的 DOM 按组件 ID
// 缓存，重画后把缓存的节点换回占位处；只有组件内容（消息被 upsert 替换）或布局变化时才重画组件内部，
// 本地查看状态（View）按组件 ID 保留，不随消息替换丢失。
import type { UiBlock, View, Ctx, Component } from './types'
import { deps, esc, type Deps } from './util'
import { lucide } from './lucide'
import * as K from './components'
import { table } from './table'
import { chart } from './chart'
import { calendar } from './calendar'
import './ui.css'

export type { UiBlock, UiAnswerRef } from './types'

const KINDS: Record<string, K.Kind> = {
  choice: K.choice, form: K.form, confirm: K.confirm, card: K.card, cards: K.cards,
  stats: K.stats, kv: K.kv, callout: K.callout, progress: K.progress, steps: K.steps,
  checklist: K.checklist, timeline: K.timeline, table, chart, calendar,
}

/** 默认可交互的组件；其余按组件内容判断（有按钮、select、interactive）。 */
function isInteractive(ui: UiBlock): boolean {
  if (typeof ui.interactive === 'boolean') return ui.interactive
  const c: any = ui.component || {}
  switch (c.type) {
    case 'choice': case 'form': case 'confirm': return true
    case 'card': return Array.isArray(c.buttons) && c.buttons.length > 0
    case 'cards': return Array.isArray(c.cards) && c.cards.some((x: any) => Array.isArray(x?.buttons) && x.buttons.length)
    case 'checklist': return !!c.interactive
    case 'table': case 'calendar': return !!c.select && c.select !== 'none'
  }
  return false
}

interface Entry { ui: UiBlock; el: HTMLElement; sig: string; view: View; bound: boolean }

const entries = new Map<string, Entry>()
/** 本次列表重画登记的组件（占位 → 数据） */
const slots = new Map<string, UiBlock>()
let compact = false

function newView(): View {
  return {
    pending: false, error: '', sel: [], otherOn: false, other: '', values: {}, errors: {}, tried: false, done: null,
    sortKey: '', sortDir: 0, filter: '', page: 0, rows: [], hidden: [], cursor: '', calSel: null, dayOpen: '',
    scroll: {}, lastPct: {}, focus: '',
  }
}

function ctxOf(e: Entry): Ctx {
  const answered = e.ui.answer != null || (e.ui.answered_at || 0) > 0
  const interactive = isInteractive(e.ui)
  return { ui: e.ui, view: e.view, compact, answered, interactive, live: interactive && !answered && !e.view.pending }
}

export function initUi(d: Partial<Deps>) {
  Object.assign(deps, d)
}

export function setCompact(v: boolean) {
  compact = v
}

/** 列表重画时，组件位置放这个占位。 */
export function uiSlot(ui: UiBlock): string {
  slots.set(ui.id, ui)
  return `<div class="ui-slot" data-ui-slot="${esc(ui.id)}"></div>`
}

/** 列表重画之前调用：记下焦点，重画之后好还原。 */
export function beforeListRender() {
  const ae = document.activeElement as HTMLElement | null
  if (ae && ae.closest && ae.closest('.ui')) {
    const inp = ae as HTMLInputElement
    let range: [number, number] | null = null
    try { if (typeof inp.selectionStart === 'number') range = [inp.selectionStart, inp.selectionEnd ?? inp.selectionStart] } catch (e) { /* 不支持选区 */ }
    return { el: ae, range }
  }
  return null
}

/** 把列表里的占位换成组件节点（新建、内容有变才重画）。 */
export function mountUis(root: HTMLElement, focus: ReturnType<typeof beforeListRender>) {
  root.querySelectorAll<HTMLElement>('[data-ui-slot]').forEach(slot => {
    const id = slot.dataset.uiSlot || ''
    const ui = slots.get(id)
    if (!ui) return
    let e = entries.get(id)
    const sig = JSON.stringify(ui) + '|' + (compact ? 1 : 0)
    if (!e) {
      const el = document.createElement('div')
      e = { ui, el, sig: '', view: newView(), bound: false }
      entries.set(id, e)
    }
    e.ui = ui
    // 宿主推来作答结果：结束「提交中」
    if (e.view.pending && (ui.answer != null || (ui.answered_at || 0) > 0)) {
      e.view.pending = false
      e.view.error = ''
    }
    slot.replaceWith(e.el)
    if (e.sig !== sig) {
      e.sig = sig
      paint(e)
    } else restoreScroll(e)
  })
  slots.clear()
  if (focus && focus.el.isConnected && document.activeElement !== focus.el) {
    focus.el.focus({ preventScroll: true })
    if (focus.range) try { (focus.el as HTMLInputElement).setSelectionRange(focus.range[0], focus.range[1]) } catch (e) { /* 不支持选区 */ }
  }
}

/** 宿主告知作答失败：恢复可操作并显示原因。 */
export function uiAnswerFailed(id: string, reason: string) {
  const e = entries.get(id)
  if (!e) return
  e.view.pending = false
  e.view.error = reason || '提交失败，请重试'
  paint(e)
}

// ---------------- 绘制 ----------------

function paint(e: Entry) {
  const c: Component = e.ui.component || ({} as any)
  const type = (c as any).type || ''
  const kind = KINDS[type]
  const el = e.el
  bind(e)
  // 记住焦点（组件内局部重画时还原）
  const ae = document.activeElement as HTMLElement | null
  const fkey = ae && el.contains(ae) ? ae.dataset.f || '' : ''
  let frange: [number, number] | null = null
  if (fkey) try { const i = ae as HTMLInputElement; if (typeof i.selectionStart === 'number') frange = [i.selectionStart, i.selectionEnd ?? i.selectionStart] } catch (x) { /* 不支持选区 */ }
  // 横向滚动位置由 scroll 事件随时记进 view.scroll（节点摘下再挂回时 scrollLeft 会归零，不能现读）

  const ctx = ctxOf(e)
  el.className = `ui ui-t-${esc(type)}${ctx.live ? ' live' : ''}${ctx.answered ? ' answered' : ''}${e.view.pending ? ' pending' : ''}`
  el.dataset.uiId = e.ui.id
  if (!kind) {
    el.innerHTML = `<div class="ui-box"><div class="ui-unknown">${lucide('circle-alert')}无法显示的组件（${esc(type || '未知类型')}）</div></div>`
    return
  }
  kind.init?.(c, ctx)
  const badge = kind.badge?.(c, ctx) || ''
  const tt = type !== 'card' && type !== 'callout' ? (c as any).title || '' : ''
  const title = tt || badge ? `<div class="ui-title"><span>${esc(tt)}</span>${badge ? `<span class="ui-badge">${esc(badge)}</span>` : ''}</div>` : ''
  let foot = ''
  if (ctx.answered && ctx.interactive) {
    foot = `<div class="ui-answered">${lucide('circle-check')}<span>已作答${e.ui.answer_text ? '：' + esc(e.ui.answer_text) : ''}</span></div>`
  } else if (e.view.error) {
    foot = `<div class="ui-error" role="alert">${lucide('circle-alert')}<span>${esc(e.view.error)}</span></div>`
  }
  const boxed = !['card', 'cards', 'stats', 'callout'].includes(type)
  const body = kind.render(c, ctx)
  el.innerHTML = boxed ? `<div class="ui-box">${title}${body}${foot}</div>` : `${title}${body}${foot}`
  restoreScroll(e)
  kind.after?.(el, ctx)
  deps.enhance(el)
  if (e.view.focus) {
    el.querySelector<HTMLElement>(`[data-f="${CSS.escape(e.view.focus)}"]`)?.focus({ preventScroll: true })
    e.view.focus = ''
  } else if (fkey) {
    const t = el.querySelector<HTMLElement>(`[data-f="${CSS.escape(fkey)}"]`)
    if (t) {
      t.focus({ preventScroll: true })
      if (frange) try { (t as HTMLInputElement).setSelectionRange(frange[0], frange[1]) } catch (x) { /* 不支持选区 */ }
    }
  }
}

function restoreScroll(e: Entry) {
  e.el.querySelectorAll<HTMLElement>('[data-sk]').forEach(s => {
    const v = e.view.scroll[s.dataset.sk!]
    if (v) s.scrollLeft = v
  })
}

// ---------------- 交互 ----------------

function bind(e: Entry) {
  if (e.bound) return
  e.bound = true
  const el = e.el
  const kindOf = () => KINDS[(e.ui.component as any)?.type || '']
  const run = (r: K.Result) => {
    if (!r) return
    if (r === 'r') return paint(e)
    if (typeof r === 'object' && 'submit' in r) {
      e.view.pending = true
      e.view.error = ''
      paint(e)
      deps.post({ type: 'uiAnswer', id: e.ui.id, value: r.submit })
    }
  }
  el.addEventListener('click', ev => {
    const t = ev.target as HTMLElement
    // 链接、看图交给 main.ts 的全局处理
    if (t.closest('[data-link]') || t.closest('[data-act]')) return
    const a = t.closest<HTMLElement>('[data-ua]')
    if (!a || !el.contains(a) || (a as HTMLButtonElement).disabled) return
    ev.preventDefault()
    const kind = kindOf()
    if (kind?.act) run(kind.act(a.dataset.ua!, a, ctxOf(e), ev))
  })
  const onInput = (ev: Event) => {
    const t = ev.target as HTMLElement
    if (!t.dataset || t.dataset.f == null) return
    const kind = kindOf()
    if (kind?.input) run(kind.input(t, ctxOf(e), ev))
  }
  el.addEventListener('input', onInput)
  el.addEventListener('change', ev => {
    // 开关、下拉框、日期在部分 WebView 里只发 change
    const t = ev.target as HTMLInputElement
    if (t.type === 'checkbox' || t.tagName === 'SELECT' || /date|time/.test(t.type)) onInput(ev)
  })
  el.addEventListener('compositionend', onInput)
  el.addEventListener('keydown', ev => {
    const t = ev.target as HTMLElement
    if (ev.key === 'Enter' && !ev.isComposing && t.tagName === 'INPUT' && (t as HTMLInputElement).type !== 'checkbox') {
      // 输入框里回车 = 点提交
      const type = (e.ui.component as any)?.type
      if (type === 'choice' || type === 'form') {
        ev.preventDefault()
        el.querySelector<HTMLButtonElement>('[data-ua="submit"]:not([disabled])')?.click()
      }
    }
    if ((ev.key === 'Enter' || ev.key === ' ') && t.getAttribute('role') === 'button' && t.dataset.ua) {
      ev.preventDefault()
      t.click()
    }
  })
  el.addEventListener('scroll', ev => {
    const s = ev.target as HTMLElement
    if (s.dataset && s.dataset.sk) e.view.scroll[s.dataset.sk] = s.scrollLeft
  }, true)
}

/** 用户消息上「来自组件」的小标记。 */
export function fromUiMark(): string {
  return `<span class="from-ui" title="来自组件" aria-label="来自组件">${lucide('mouse-pointer-click')}</span>`
}
