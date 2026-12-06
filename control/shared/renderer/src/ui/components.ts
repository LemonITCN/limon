// 选择、表单、确认、卡片、统计、键值、提示、进度、步骤、清单、时间线。
import type { Ctx, ChoiceC, FormC, Field, ConfirmC, CardC, CardsC, StatsC, KvC, CalloutC, ProgressC, ProgressItem, StepsC, ChecklistC, TimelineC } from './types'
import { esc, md, arr, color, isUrl, num, submitBtn, fmtNum } from './util'
import { lucide } from './lucide'
import { fmtDTShort } from './dates'

export type Result = void | 'r' | { submit: any }

export interface Kind {
  render(c: any, ctx: Ctx): string
  act?(ua: string, t: HTMLElement, ctx: Ctx, ev: Event): Result
  input?(t: HTMLElement, ctx: Ctx, ev: Event): Result
  after?(root: HTMLElement, ctx: Ctx): void
  /** 标题行右侧的小字（如清单完成数） */
  badge?(c: any, ctx: Ctx): string
  init?(c: any, ctx: Ctx): void
}

const dis = (ctx: Ctx) => (ctx.live ? '' : ' disabled')

// ---------------- choice ----------------

export const choice: Kind = {
  render(c: ChoiceC, ctx) {
    const ans = ctx.answered ? ctx.ui.answer || {} : null
    const sel: string[] = ans ? arr(ans.selected) : ctx.view.sel
    const otherOn = ans ? !!ans.other : ctx.view.otherOn
    const other = ans ? String(ans.other || '') : ctx.view.other
    const multi = !!c.multiple
    const mark = (on: boolean) => `<span class="opt-mark ${multi ? 'box' : 'radio'}">${on ? lucide('check') : ''}</span>`
    const opts = arr(c.options).map(o => {
      const on = sel.includes(o.value)
      return `<button class="opt${on ? ' on' : ''}" data-ua="opt" data-v="${esc(o.value)}"${dis(ctx)}>${mark(on)}<span class="opt-text"><span class="opt-label">${esc(o.label)}</span>${o.description ? `<span class="opt-desc">${esc(o.description)}</span>` : ''}</span></button>`
    })
    if (c.allow_other) {
      opts.push(`<button class="opt${otherOn ? ' on' : ''}" data-ua="other"${dis(ctx)}>${mark(otherOn)}<span class="opt-text"><span class="opt-label">其他</span></span></button>`)
      if (otherOn) opts.push(`<div class="opt-other"><input class="inp" data-f="other" type="text" maxlength="500" placeholder="请填写" value="${esc(other)}"${ctx.live ? '' : ' disabled'}></div>`)
    }
    const needSubmit = multi || otherOn
    let foot = ''
    if (ctx.live || (ctx.view.pending && needSubmit)) {
      if (needSubmit) {
        const lim = multi && (c.min || c.max) ? `<span class="ui-hint">${c.min && c.max ? (c.min === c.max ? `选 ${c.min} 项` : `选 ${c.min}–${c.max} 项`) : c.min ? `至少选 ${c.min} 项` : `最多选 ${c.max} 项`}</span>` : ''
        foot = `<div class="ui-foot">${lim}${submitBtn(c.submit_label || '确定', { pending: ctx.view.pending })}</div>`
      }
    }
    return `${c.question ? `<div class="ui-question">${md(c.question)}</div>` : ''}<div class="opts">${opts.join('')}</div>${foot}`
  },
  act(ua, t, ctx) {
    const c = ctx.ui.component as ChoiceC
    const v = ctx.view
    if (ua === 'opt') {
      const val = t.dataset.v || ''
      if (!c.multiple) {
        v.sel = [val]
        v.otherOn = false
        return { submit: { selected: [val], other: '' } }
      }
      const i = v.sel.indexOf(val)
      if (i >= 0) v.sel.splice(i, 1)
      else {
        const count = v.sel.length + (v.otherOn ? 1 : 0)
        if (c.max && count >= c.max) {
          v.error = `最多选 ${c.max} 项`
          return 'r'
        }
        v.sel.push(val)
      }
      v.error = ''
      return 'r'
    }
    if (ua === 'other') {
      if (!c.multiple) v.sel = []
      else if (!v.otherOn && c.max && v.sel.length >= c.max) {
        v.error = `最多选 ${c.max} 项`
        return 'r'
      }
      v.otherOn = !v.otherOn
      if (v.otherOn) v.focus = 'other'
      v.error = ''
      return 'r'
    }
    if (ua === 'submit') {
      const other = v.other.trim()
      if (v.otherOn && !other) { v.error = '请填写「其他」的内容'; return 'r' }
      const n = v.sel.length + (v.otherOn ? 1 : 0)
      if (n === 0) { v.error = '请至少选一项'; return 'r' }
      if (c.multiple && c.min && n < c.min) { v.error = `至少选 ${c.min} 项`; return 'r' }
      if (c.multiple && c.max && n > c.max) { v.error = `最多选 ${c.max} 项`; return 'r' }
      const order = arr(c.options).map(o => o.value)
      const selected = v.sel.slice().sort((a, b) => order.indexOf(a) - order.indexOf(b))
      return { submit: { selected, other: v.otherOn ? other : '' } }
    }
  },
  input(t, ctx) {
    if (t.dataset.f === 'other') ctx.view.other = (t as HTMLInputElement).value
  },
}

// ---------------- form ----------------

function fieldKind(f: Field) {
  return f.kind || 'text'
}

function emptyValue(f: Field): any {
  switch (fieldKind(f)) {
    case 'switch': return false
    case 'multiselect': return []
    case 'slider': return f.min ?? 0
    default: return ''
  }
}

function fieldError(f: Field, raw: any): string {
  const k = fieldKind(f)
  const empty = raw == null || raw === '' || (Array.isArray(raw) && raw.length === 0)
  if (empty) return f.required && k !== 'switch' ? '必填' : ''
  if (k === 'number' || k === 'slider') {
    const n = num(raw)
    if (n == null) return '请输入数字'
    if (f.min != null && n < f.min) return `不能小于 ${f.min}`
    if (f.max != null && n > f.max) return `不能大于 ${f.max}`
  }
  if (k === 'select' && raw !== '' && !arr(f.options).some(o => o.value === raw)) return '请选择'
  return ''
}

export const form: Kind = {
  init(c: FormC, ctx) {
    const vals = ctx.view.values
    for (const f of arr(c.fields)) {
      if (f.name in vals) continue
      const d = f.default
      vals[f.name] = d !== undefined && d !== null ? (Array.isArray(d) ? d.slice() : d) : emptyValue(f)
    }
  },
  render(c: FormC, ctx) {
    const ans = ctx.answered ? (ctx.ui.answer || {}).values || {} : null
    const vals = ans || ctx.view.values
    const off = ctx.live ? '' : ' disabled'
    const rows = arr(c.fields).map(f => {
      // 已作答时没填的选填项不再显示
      if (ans && !(f.name in ans)) return ''
      const k = fieldKind(f)
      const v = vals[f.name]
      const err = !ans && ctx.view.tried ? ctx.view.errors[f.name] || '' : ''
      const id = `f-${esc(ctx.ui.id)}-${esc(f.name)}`
      const fa = `data-f="f:${esc(f.name)}" id="${id}"`
      const ph = f.placeholder ? ` placeholder="${esc(f.placeholder)}"` : ''
      let ctl = ''
      switch (k) {
        case 'textarea':
          ctl = `<textarea class="inp" rows="3" ${fa}${ph}${off}>${esc(v ?? '')}</textarea>`
          break
        case 'number':
          ctl = `<input class="inp" type="number" inputmode="decimal" ${fa}${ph}${f.min != null ? ` min="${f.min}"` : ''}${f.max != null ? ` max="${f.max}"` : ''}${f.step != null ? ` step="${f.step}"` : ' step="any"'} value="${esc(v ?? '')}"${off}>`
          break
        case 'select':
          ctl = `<div class="sel-wrap"><select class="inp" ${fa}${off}><option value=""${v === '' || v == null ? ' selected' : ''}>${esc(f.placeholder || '请选择')}</option>${arr(f.options).map(o => `<option value="${esc(o.value)}"${o.value === v ? ' selected' : ''}>${esc(o.label)}</option>`).join('')}</select>${lucide('chevron-down', 'sel-chev')}</div>`
          break
        case 'multiselect': {
          const list: string[] = Array.isArray(v) ? v : []
          ctl = `<div class="chips" role="group" aria-labelledby="${id}-l">${arr(f.options).map(o => `<button class="chip-opt${list.includes(o.value) ? ' on' : ''}" data-ua="ms" data-n="${esc(f.name)}" data-v="${esc(o.value)}"${off}>${list.includes(o.value) ? lucide('check') : ''}${esc(o.label)}</button>`).join('')}</div>`
          break
        }
        case 'date':
        case 'time':
        case 'datetime':
          ctl = `<input class="inp" type="${k === 'datetime' ? 'datetime-local' : k}" ${fa} value="${esc(v ?? '')}"${off}>`
          break
        case 'slider': {
          const min = f.min ?? 0, max = f.max ?? 100
          ctl = `<div class="slider"><input type="range" ${fa} min="${min}" max="${max}" step="${f.step ?? 1}" value="${esc(v ?? min)}"${off}><span class="slider-v" data-sv="${esc(f.name)}">${esc(fmtNum(Number(v ?? min)))}</span></div>`
          break
        }
        case 'switch':
          ctl = `<label class="switch"><input type="checkbox" ${fa}${v ? ' checked' : ''}${off}><span class="switch-track"><span class="switch-knob"></span></span></label>`
          break
        default:
          ctl = `<input class="inp" type="text" ${fa}${ph} value="${esc(v ?? '')}"${off}>`
      }
      const label = `<label class="f-label" id="${id}-l" for="${id}">${esc(f.label || f.name)}${f.required ? '<span class="req">*</span>' : ''}</label>`
      const help = f.description ? `<div class="f-help">${esc(f.description)}</div>` : ''
      const errHtml = `<div class="f-err" data-err="${esc(f.name)}">${esc(err)}</div>`
      return `<div class="f-row f-${k}${err ? ' invalid' : ''}" data-row="${esc(f.name)}">${k === 'switch' ? `<div class="f-inline">${label}${ctl}</div>` : label + ctl}${help}${errHtml}</div>`
    })
    const foot = ctx.live || ctx.view.pending ? `<div class="ui-foot">${submitBtn(c.submit_label || '提交', { pending: ctx.view.pending })}</div>` : ''
    return `${c.description ? `<div class="ui-question">${md(c.description)}</div>` : ''}<div class="f-rows">${rows.join('')}</div>${foot}`
  },
  input(t, ctx, ev) {
    const c = ctx.ui.component as FormC
    const f = t.dataset.f || ''
    if (!f.startsWith('f:')) return
    const name = f.slice(2)
    const field = arr(c.fields).find(x => x.name === name)
    if (!field) return
    const k = fieldKind(field)
    const el = t as HTMLInputElement
    if (k === 'switch') ctx.view.values[name] = el.checked
    else if (k === 'slider') {
      ctx.view.values[name] = Number(el.value)
      const sv = el.parentElement?.querySelector<HTMLElement>('[data-sv]')
      if (sv) sv.textContent = fmtNum(Number(el.value))
    } else ctx.view.values[name] = el.value
    if (ctx.view.tried) updateFieldError(t, field, ctx)
    void ev
  },
  act(ua, t, ctx) {
    const c = ctx.ui.component as FormC
    const v = ctx.view
    if (ua === 'ms') {
      const name = t.dataset.n || '', val = t.dataset.v || ''
      const list: string[] = Array.isArray(v.values[name]) ? v.values[name] : (v.values[name] = [])
      const i = list.indexOf(val)
      i >= 0 ? list.splice(i, 1) : list.push(val)
      if (v.tried) {
        const field = arr(c.fields).find(x => x.name === name)
        if (field) v.errors[name] = fieldError(field, list)
      }
      return 'r'
    }
    if (ua === 'submit') {
      const errors: Record<string, string> = {}
      const out: Record<string, any> = {}
      for (const f of arr(c.fields)) {
        const raw = v.values[f.name]
        const e = fieldError(f, raw)
        if (e) { errors[f.name] = e; continue }
        const k = fieldKind(f)
        const empty = raw == null || raw === '' || (Array.isArray(raw) && raw.length === 0)
        if (k === 'switch') out[f.name] = !!raw
        else if (k === 'multiselect') out[f.name] = Array.isArray(raw) ? arr(f.options).map(o => o.value).filter(x => raw.includes(x)) : []
        else if (empty) continue
        else if (k === 'number' || k === 'slider') out[f.name] = num(raw)
        else out[f.name] = String(raw).trim()
      }
      v.errors = errors
      v.tried = true
      if (Object.keys(errors).length) {
        v.error = ''
        const root = t.closest<HTMLElement>('.ui')
        if (root) root.dataset.focusErr = '1'
        return 'r'
      }
      return { submit: { values: out } }
    }
  },
  after(root, ctx) {
    // 校验失败后把焦点移到第一个出错的字段
    if (ctx.view.tried && root.dataset.focusErr === '1') {
      root.dataset.focusErr = ''
      root.querySelector<HTMLElement>('.f-row.invalid [data-f]')?.focus()
    }
  },
}

function updateFieldError(t: HTMLElement, field: Field, ctx: Ctx) {
  const e = fieldError(field, ctx.view.values[field.name])
  ctx.view.errors[field.name] = e
  const row = t.closest<HTMLElement>('.f-row')
  if (!row) return
  row.classList.toggle('invalid', !!e)
  const er = row.querySelector<HTMLElement>('.f-err')
  if (er) er.textContent = e
}

// ---------------- confirm ----------------

export const confirm: Kind = {
  render(c: ConfirmC, ctx) {
    const ans = ctx.answered ? ctx.ui.answer || {} : null
    const chosen = ans ? (ans.confirmed ? '1' : '0') : ctx.view.pending ? ctx.view.sel[0] : ''
    const b = (v: string, label: string, cls: string) => {
      const on = chosen === v
      return `<button class="btn ${cls}${on ? ' chosen' : ''}${chosen && !on ? ' faded' : ''}" data-ua="cf" data-v="${v}"${dis(ctx)}>${on && ctx.view.pending ? '<span class="spin"></span>' : on ? lucide('check') : ''}${esc(label)}</button>`
    }
    return `${c.message ? `<div class="ui-question">${md(c.message)}</div>` : ''}<div class="ui-foot">${b('0', c.cancel_label || '取消', '')}${b('1', c.confirm_label || '确认', c.danger ? 'danger' : 'primary')}</div>`
  },
  act(ua, t, ctx) {
    if (ua !== 'cf') return
    const v = t.dataset.v === '1'
    ctx.view.sel = [v ? '1' : '0']
    return { submit: { confirmed: v } }
  },
}

// ---------------- card / cards ----------------

function cardHtml(card: CardC, idx: number, ctx: Ctx, interactive: boolean): string {
  const ans = ctx.answered ? ctx.ui.answer || {} : null
  const pendingBtn = ctx.view.pending ? ctx.view.sel : null
  const chosenCard = ans ? Number(ans.card ?? 0) === idx : pendingBtn ? pendingBtn[1] === String(idx) : false
  const chosenBtn = ans ? (chosenCard ? String(ans.button) : '') : chosenCard && pendingBtn ? pendingBtn[0] : ''
  const col = color(card.color)
  const ic = lucide(card.icon)
  const head = card.title || card.subtitle || ic
    ? `<div class="card-head">${ic ? `<span class="card-icon" style="--c:${col}">${ic}</span>` : ''}<div class="card-titles">${card.title ? `<div class="card-title">${esc(card.title)}</div>` : ''}${card.subtitle ? `<div class="card-sub">${esc(card.subtitle)}</div>` : ''}</div></div>`
    : ''
  const img = card.attachment ? `<button class="card-img" data-act="openImage" data-id="${esc(card.attachment)}" data-name="${esc(card.title || '图片')}"><img data-att="${esc(card.attachment)}" data-thumb="0" alt="${esc(card.title || '')}"></button>` : ''
  const fields = arr(card.fields).length ? `<dl class="card-fields">${arr(card.fields).map(f => `<div><dt>${esc(f.label)}</dt><dd>${esc(f.value)}</dd></div>`).join('')}</dl>` : ''
  const links = arr(card.links).filter(l => isUrl(l.url))
  const linksHtml = links.length ? `<div class="card-links">${links.map(l => `<a href="#" data-link="${esc(l.url)}">${esc(l.label || l.url)}${lucide('external-link')}</a>`).join('')}</div>` : ''
  const btns = arr(card.buttons)
  const btnsHtml = btns.length && interactive
    ? `<div class="card-btns">${btns.map(b => {
        const on = chosenBtn === b.value
        return `<button class="btn${b.primary ? ' primary' : ''}${on ? ' chosen' : ''}${chosenBtn && !on ? ' faded' : ''}" data-ua="cardbtn" data-card="${idx}" data-v="${esc(b.value)}"${dis(ctx)}>${on && ctx.view.pending ? '<span class="spin"></span>' : on ? lucide('check') : ''}${esc(b.label)}</button>`
      }).join('')}</div>`
    : ''
  return `<div class="ui-card${chosenCard && (ans || pendingBtn) ? ' chosen' : ''}">${img}${head}${md(card.body)}${fields}${linksHtml}${btnsHtml}</div>`
}

export const card: Kind = {
  render(c: CardC, ctx) {
    return cardHtml(c, 0, ctx, ctx.interactive)
  },
  act(ua, t, ctx) {
    if (ua !== 'cardbtn') return
    const cardIdx = Number(t.dataset.card || 0)
    ctx.view.sel = [t.dataset.v || '', String(cardIdx)]
    return { submit: { button: t.dataset.v || '', card: cardIdx } }
  },
}

export const cards: Kind = {
  render(c: CardsC, ctx) {
    const layout = ctx.compact ? 'list' : c.layout === 'list' ? 'list' : 'grid'
    return `<div class="card-grid ${layout}">${arr(c.cards).slice(0, 12).map((x, i) => cardHtml(x, i, ctx, ctx.interactive)).join('')}</div>`
  },
  act: card.act,
}

// ---------------- stats / kv / callout ----------------

export const stats: Kind = {
  render(c: StatsC) {
    return `<div class="stats">${arr(c.items).map(it => {
      const tr = it.trend || ''
      const ic = tr === 'up' ? lucide('trending-up') : tr === 'down' ? lucide('trending-down') : tr === 'flat' ? lucide('minus') : ''
      const delta = it.delta || ic ? `<span class="stat-delta ${tr}">${ic}${esc(it.delta || '')}</span>` : ''
      return `<div class="stat"><div class="stat-label">${esc(it.label)}</div><div class="stat-value">${esc(it.value)}</div>${delta || it.hint ? `<div class="stat-foot">${delta}${it.hint ? `<span class="stat-hint">${esc(it.hint)}</span>` : ''}</div>` : ''}</div>`
    }).join('')}</div>`
  },
}

export const kv: Kind = {
  render(c: KvC) {
    return `<dl class="kv">${arr(c.items).map(it => `<div class="kv-row"><dt>${esc(it.key)}</dt><dd>${esc(it.value)}</dd></div>`).join('')}</dl>`
  },
}

const LEVEL_ICON: Record<string, string> = { info: 'info', success: 'circle-check', warning: 'triangle-alert', error: 'circle-x' }

export const callout: Kind = {
  render(c: CalloutC) {
    const lv = LEVEL_ICON[c.level || ''] ? c.level! : 'info'
    return `<div class="callout ${lv}"><span class="callout-ic">${lucide(LEVEL_ICON[lv])}</span><div class="callout-body">${c.title ? `<div class="callout-title">${esc(c.title)}</div>` : ''}${md(c.text)}</div></div>`
  },
}

// ---------------- progress ----------------

export const progress: Kind = {
  render(c: ProgressC, ctx) {
    const items: ProgressItem[] = Array.isArray(c.items) && c.items.length ? c.items : [c]
    return `<div class="prog-list">${items.map((it, i) => {
      const max = num(it.max) && it.max! > 0 ? it.max! : 100
      const val = num(it.value)
      const st = it.status || (val != null && val >= max ? 'done' : 'running')
      const pct = val == null ? null : Math.max(0, Math.min(100, (val / max) * 100))
      const from = ctx.view.lastPct[i] ?? pct
      const stIc = st === 'done' ? lucide('circle-check', 'prog-st') : st === 'error' ? lucide('circle-x', 'prog-st') : ''
      const right = [it.detail ? esc(it.detail) : '', pct != null ? `${Math.round(pct)}%` : ''].filter(Boolean).join('<span class="dot-sep">·</span>')
      const bar = pct == null
        ? `<div class="prog-track"><div class="prog-bar indet"></div></div>`
        : `<div class="prog-track"><div class="prog-bar" style="width:${from}%" data-to="${pct}" data-i="${i}"></div></div>`
      return `<div class="prog ${st}"><div class="prog-head"><span class="prog-label">${stIc}${esc(it.label || '')}</span><span class="prog-right">${right}</span></div>${bar}</div>`
    }).join('')}</div>`
  },
  after(root, ctx) {
    const bars = root.querySelectorAll<HTMLElement>('.prog-bar[data-to]')
    const apply = () => bars.forEach(b => {
      const to = Number(b.dataset.to)
      b.style.width = to + '%'
      ctx.view.lastPct[Number(b.dataset.i)] = to
    })
    // 先让旧宽度生效再过渡到新宽度
    requestAnimationFrame(() => requestAnimationFrame(apply))
    setTimeout(apply, 120)
  },
}

// ---------------- steps ----------------

function stepMark(st: string, i: number) {
  if (st === 'done') return lucide('check')
  if (st === 'error') return lucide('x')
  if (st === 'skipped') return lucide('minus')
  return `<span class="step-n">${i + 1}</span>`
}

export const steps: Kind = {
  render(c: StepsC, ctx) {
    const list = arr(c.steps)
    const vertical = c.direction === 'vertical' || (ctx.compact && list.length > 4)
    const items = list.map((s, i) => {
      const st = s.status || 'pending'
      return `<li class="st ${st}"><div class="st-rail"><span class="st-mark">${stepMark(st, i)}</span></div><div class="st-text"><div class="st-title">${esc(s.title)}</div>${s.description ? `<div class="st-desc">${vertical ? md(s.description) : esc(s.description)}</div>` : ''}</div></li>`
    })
    return `<ol class="ui-steps ${vertical ? 'v' : 'h'}"${vertical ? '' : ' data-sk="h"'}>${items.join('')}</ol>`
  },
}

// ---------------- checklist ----------------

export const checklist: Kind = {
  init(c: ChecklistC, ctx) {
    if (ctx.view.done == null) ctx.view.done = arr(c.items).map((it, i) => (it.done ? i : -1)).filter(i => i >= 0)
  },
  render(c: ChecklistC, ctx) {
    const items = arr(c.items)
    const ans = ctx.answered ? ctx.ui.answer || {} : null
    const done: number[] = ans ? arr(ans.done) : ctx.interactive ? ctx.view.done || [] : items.map((it, i) => (it.done ? i : -1)).filter(i => i >= 0)
    const rows = items.map((it, i) => {
      const on = done.includes(i)
      const inner = `<span class="opt-mark box">${on ? lucide('check') : ''}</span><span class="cl-text">${esc(it.text)}</span>`
      return ctx.interactive
        ? `<button class="cl-item${on ? ' on' : ''}" data-ua="cl" data-i="${i}"${dis(ctx)}>${inner}</button>`
        : `<div class="cl-item static${on ? ' on' : ''}">${inner}</div>`
    })
    const foot = ctx.interactive && (ctx.live || ctx.view.pending) ? `<div class="ui-foot"><span class="ui-hint">已勾选 ${done.length} 项</span>${submitBtn(c.submit_label || '完成', { pending: ctx.view.pending })}</div>` : ''
    return `<div class="cl">${rows.join('')}</div>${foot}`
  },
  badge(c: ChecklistC, ctx) {
    if (ctx.interactive) return ''
    const items = arr(c.items)
    return `${items.filter(it => it.done).length} / ${items.length}`
  },
  act(ua, t, ctx) {
    const v = ctx.view
    if (ua === 'cl') {
      const i = Number(t.dataset.i)
      const d = v.done || (v.done = [])
      const k = d.indexOf(i)
      k >= 0 ? d.splice(k, 1) : d.push(i)
      return 'r'
    }
    if (ua === 'submit') return { submit: { done: (v.done || []).slice().sort((a, b) => a - b) } }
  },
}

// ---------------- timeline ----------------

export const timeline: Kind = {
  render(c: TimelineC) {
    return `<ol class="tl">${arr(c.items).map(it => {
      const st = it.status || 'pending'
      const ic = lucide(it.icon)
      return `<li class="tl-item ${st}"><div class="tl-rail"><span class="tl-dot${ic ? ' has-ic' : ''}">${ic || (st === 'done' ? lucide('check') : st === 'error' ? lucide('x') : '')}</span></div><div class="tl-body">${it.time ? `<div class="tl-time">${esc(fmtDTShort(it.time))}</div>` : ''}<div class="tl-title">${esc(it.title)}</div>${it.description ? `<div class="tl-desc">${md(it.description)}</div>` : ''}</div></li>`
    }).join('')}</ol>`
  },
}
