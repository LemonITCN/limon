// 图表：bar、line、area、pie、donut；堆叠、横向。SVG 自绘，按容器实际宽度画（文字不随宽度缩放），
// 宽度变化时重画；悬停或点按显示数值。
import type { Ctx, ChartC, Series } from './types'
import type { Kind } from './components'
import { esc, arr, num, fmtNum, COLORS, PALETTE, color } from './util'

interface S { name: string; data: (number | null)[]; color: string; idx: number }

function seriesOf(c: ChartC): S[] {
  return arr<Series>(c.series).slice(0, 12).map((s, i) => ({
    name: s.name || (arr(c.series).length > 1 ? `系列 ${i + 1}` : ''),
    data: arr(s.data).slice(0, 500).map(v => num(v)),
    color: s.color && COLORS[s.color] ? color(s.color) : COLORS[PALETTE[i % PALETTE.length]],
    idx: i,
  }))
}

function isPie(c: ChartC) {
  return c.kind === 'pie' || c.kind === 'donut'
}

function fmtV(v: number, unit?: string) {
  return fmtNum(v) + (unit ? ' ' + unit : '')
}

/** 估算文字宽度（11px 字号）。 */
function textW(s: string, fs = 11) {
  let w = 0
  for (const ch of s) w += /[⺀-￿]/.test(ch) ? fs : fs * 0.58
  return w
}

function clip(s: string, maxW: number, fs = 11) {
  if (textW(s, fs) <= maxW) return s
  let out = ''
  for (const ch of s) {
    if (textW(out + ch + '…', fs) > maxW) break
    out += ch
  }
  return out + '…'
}

function niceStep(range: number, count: number) {
  const raw = range / Math.max(1, count)
  const p = Math.pow(10, Math.floor(Math.log10(raw)))
  const f = raw / p
  return (f <= 1 ? 1 : f <= 2 ? 2 : f <= 2.5 ? 2.5 : f <= 5 ? 5 : 10) * p
}

function niceScale(min: number, max: number, count: number) {
  if (min === max) {
    if (max === 0) max = 1
    else if (max > 0) min = 0
    else max = 0
  }
  const step = niceStep(max - min, count)
  const lo = Math.floor(min / step) * step
  const hi = Math.ceil(max / step) * step
  const ticks: number[] = []
  for (let v = lo; v <= hi + step / 2; v += step) ticks.push(Math.abs(v) < step / 1e6 ? 0 : +v.toPrecision(12))
  return { lo, hi, ticks }
}

function shortNum(v: number) {
  const a = Math.abs(v)
  if (a >= 1e8) return +(v / 1e8).toFixed(2) + '亿'
  if (a >= 1e4) return +(v / 1e4).toFixed(2) + '万'
  return fmtNum(v)
}

// ---------------- 绘制 ----------------

const SVG = (w: number, h: number, inner: string, label: string) =>
  `<svg class="chart-svg" width="${w}" height="${h}" viewBox="0 0 ${w} ${h}" role="img" aria-label="${esc(label)}">${inner}</svg>`

function drawCartesian(plot: HTMLElement, c: ChartC, ctx: Ctx, W: number) {
  const all = seriesOf(c)
  const vis = all.filter(s => !ctx.view.hidden.includes(s.idx))
  const xs = arr(c.x).map(String)
  const n = Math.max(xs.length, ...all.map(s => s.data.length), 0)
  const labels = Array.from({ length: n }, (_, i) => xs[i] ?? String(i + 1))
  const kind = c.kind === 'line' || c.kind === 'area' ? c.kind : 'bar'
  const stacked = !!c.stacked && vis.length > 1
  const horiz = kind === 'bar' && !!c.horizontal

  // 取值范围
  let min = Infinity, max = -Infinity
  const pos = new Array(n).fill(0), neg = new Array(n).fill(0)
  for (const s of vis) {
    for (let i = 0; i < n; i++) {
      const v = s.data[i]
      if (v == null) continue
      if (stacked) { if (v >= 0) pos[i] += v; else neg[i] += v }
      else { min = Math.min(min, v); max = Math.max(max, v) }
    }
  }
  if (stacked) { min = Math.min(...neg); max = Math.max(...pos) }
  if (!isFinite(min)) { min = 0; max = 1 }
  if (kind !== 'line' || min > 0 && min < max * 0.5) min = Math.min(0, min)
  if (kind !== 'line') max = Math.max(0, max)
  const H0 = ctx.compact ? 200 : 240

  const sc = niceScale(min, max, horiz ? Math.max(2, Math.floor(W / 90)) : 5)
  const tickLabels = sc.ticks.map(shortNum)
  let out = ''

  if (!horiz) {
    const padL = Math.ceil(Math.max(...tickLabels.map(t => textW(t)))) + 10
    const padR = 10, padT = 10, padB = 24
    const H = H0
    const pw = Math.max(10, W - padL - padR), ph = H - padT - padB
    const y = (v: number) => padT + ph - ((v - sc.lo) / (sc.hi - sc.lo)) * ph
    const band = pw / Math.max(1, n)
    const cx = (i: number) => padL + band * i + band / 2
    // 网格与刻度
    sc.ticks.forEach((t, k) => {
      const yy = Math.round(y(t)) + 0.5
      out += `<line x1="${padL}" x2="${W - padR}" y1="${yy}" y2="${yy}" class="${t === 0 ? 'axis' : 'grid'}"/>`
      out += `<text x="${padL - 6}" y="${yy + 4}" text-anchor="end" class="tick">${esc(tickLabels[k])}</text>`
    })
    // x 标签（太密时隔几个显示一个）
    const lw = Math.max(...labels.map(l => textW(l)), 10) + 8
    const every = Math.max(1, Math.ceil(lw / band))
    labels.forEach((l, i) => {
      if (i % every) return
      out += `<text x="${cx(i)}" y="${H - 6}" text-anchor="middle" class="tick">${esc(clip(l, band * every - 4))}</text>`
    })
    out += `<g class="hl"></g>`
    if (kind === 'bar') {
      const gw = band * (n > 40 ? 0.86 : 0.68)
      const k = stacked ? 1 : vis.length
      const bw = Math.max(1, gw / Math.max(1, k))
      const accP = new Array(n).fill(0), accN = new Array(n).fill(0)
      vis.forEach((s, si) => {
        for (let i = 0; i < n; i++) {
          const v = s.data[i]
          if (v == null) continue
          let y0: number, y1: number
          if (stacked) {
            const base = v >= 0 ? accP[i] : accN[i]
            y0 = y(base); y1 = y(base + v)
            if (v >= 0) accP[i] += v; else accN[i] += v
          } else { y0 = y(0); y1 = y(v) }
          const x = padL + band * i + (band - gw) / 2 + (stacked ? 0 : bw * si)
          const top = Math.min(y0, y1), h = Math.max(1, Math.abs(y1 - y0))
          out += `<rect x="${x.toFixed(1)}" y="${top.toFixed(1)}" width="${Math.max(1, bw - (k > 1 && bw > 4 ? 1.5 : 0)).toFixed(1)}" height="${h.toFixed(1)}" rx="${bw > 8 ? 2 : 0}" fill="${s.color}"/>`
        }
      })
    } else {
      const acc = new Array(n).fill(0)
      const layers: { s: S; top: (number | null)[]; base: number[] }[] = []
      vis.forEach(s => {
        const base = acc.slice()
        const top = s.data.slice(0, n).concat(new Array(Math.max(0, n - s.data.length)).fill(null)).map((v, i) => {
          if (v == null) return null
          if (stacked) { acc[i] += v; return acc[i] }
          return v
        })
        layers.push({ s, top, base })
      })
      // 面积在下，线在上
      if (kind === 'area') {
        layers.slice().reverse().forEach(L => {
          let seg: string[] = [], segB: string[] = []
          const flush = () => {
            if (seg.length > 1) out += `<path d="M${seg.join('L')}L${segB.reverse().join('L')}Z" fill="${L.s.color}" fill-opacity="${stacked ? 0.55 : 0.16}" stroke="none"/>`
            seg = []; segB = []
          }
          L.top.forEach((v, i) => {
            if (v == null) return flush()
            seg.push(`${cx(i).toFixed(1)},${y(v).toFixed(1)}`)
            segB.push(`${cx(i).toFixed(1)},${y(stacked ? L.base[i] : Math.max(sc.lo, Math.min(0, sc.hi))).toFixed(1)}`)
          })
          flush()
        })
      }
      layers.forEach(L => {
        let d = ''
        let pen = false
        L.top.forEach((v, i) => {
          if (v == null) { pen = false; return }
          d += `${pen ? 'L' : 'M'}${cx(i).toFixed(1)},${y(v).toFixed(1)}`
          pen = true
        })
        out += `<path d="${d}" fill="none" stroke="${L.s.color}" stroke-width="2" stroke-linejoin="round" stroke-linecap="round"/>`
        if (n <= 40) L.top.forEach((v, i) => { if (v != null) out += `<circle cx="${cx(i).toFixed(1)}" cy="${y(v).toFixed(1)}" r="2.6" fill="var(--bg)" stroke="${L.s.color}" stroke-width="1.6"/>` })
      })
    }
    out += `<rect class="hit" x="${padL}" y="${padT}" width="${pw}" height="${ph}" fill="transparent"/>`
    plot.innerHTML = SVG(W, H, out, c.title || '图表') + '<div class="chart-tip" hidden></div>'
    bindHover(plot, c, vis, labels, i => {
      const g = plot.querySelector('.hl')!
      g.innerHTML = i < 0 ? '' : kind === 'bar'
        ? `<rect x="${padL + band * i}" y="${padT}" width="${band}" height="${ph}" class="band"/>`
        : `<line x1="${cx(i)}" x2="${cx(i)}" y1="${padT}" y2="${padT + ph}" class="guide"/>`
    }, (px) => Math.floor((px - padL) / band), n)
  } else {
    // 横向条形图：类目在纵轴
    const k = stacked ? 1 : Math.max(1, vis.length)
    const rowH = Math.max(22, Math.min(40, 10 + k * 12))
    const padT = 6, padB = 22, padR = 12
    const maxLab = Math.min(W * 0.32, Math.max(...labels.map(l => textW(l)), 10))
    const padL = Math.ceil(maxLab) + 12
    const ph = rowH * Math.max(1, n)
    const H = padT + ph + padB
    const pw = Math.max(10, W - padL - padR)
    const x = (v: number) => padL + ((v - sc.lo) / (sc.hi - sc.lo)) * pw
    sc.ticks.forEach((t, j) => {
      const xx = Math.round(x(t)) + 0.5
      out += `<line x1="${xx}" x2="${xx}" y1="${padT}" y2="${padT + ph}" class="${t === 0 ? 'axis' : 'grid'}"/>`
      out += `<text x="${xx}" y="${H - 6}" text-anchor="middle" class="tick">${esc(tickLabels[j])}</text>`
    })
    labels.forEach((l, i) => {
      out += `<text x="${padL - 8}" y="${padT + rowH * i + rowH / 2 + 4}" text-anchor="end" class="tick cat">${esc(clip(l, maxLab))}</text>`
    })
    out += `<g class="hl"></g>`
    const gh = rowH * 0.7
    const bh = gh / k
    const accP = new Array(n).fill(0), accN = new Array(n).fill(0)
    vis.forEach((s, si) => {
      for (let i = 0; i < n; i++) {
        const v = s.data[i]
        if (v == null) continue
        let x0: number, x1: number
        if (stacked) {
          const base = v >= 0 ? accP[i] : accN[i]
          x0 = x(base); x1 = x(base + v)
          if (v >= 0) accP[i] += v; else accN[i] += v
        } else { x0 = x(0); x1 = x(v) }
        const yy = padT + rowH * i + (rowH - gh) / 2 + (stacked ? 0 : bh * si)
        out += `<rect x="${Math.min(x0, x1).toFixed(1)}" y="${yy.toFixed(1)}" width="${Math.max(1, Math.abs(x1 - x0)).toFixed(1)}" height="${Math.max(1, bh - (k > 1 ? 1.5 : 0)).toFixed(1)}" rx="${bh > 8 ? 2 : 0}" fill="${s.color}"/>`
      }
    })
    out += `<rect class="hit" x="${padL}" y="${padT}" width="${pw}" height="${ph}" fill="transparent"/>`
    plot.innerHTML = SVG(W, H, out, c.title || '图表') + '<div class="chart-tip" hidden></div>'
    bindHover(plot, c, vis, labels, i => {
      plot.querySelector('.hl')!.innerHTML = i < 0 ? '' : `<rect x="${padL}" y="${padT + rowH * i}" width="${pw}" height="${rowH}" class="band"/>`
    }, (_px, py) => Math.floor((py - padT) / rowH), n)
  }
}

function bindHover(plot: HTMLElement, c: ChartC, vis: S[], labels: string[], hl: (i: number) => void, pick: (px: number, py: number) => number, n: number) {
  const svg = plot.querySelector('svg')!
  const tip = plot.querySelector<HTMLElement>('.chart-tip')!
  const stacked = !!c.stacked && vis.length > 1
  let last = -1
  const show = (ev: PointerEvent) => {
    const r = svg.getBoundingClientRect()
    const px = ev.clientX - r.left, py = ev.clientY - r.top
    const hit = (ev.target as Element).closest('.hit')
    const i = hit ? pick(px, py) : -1
    if (i < 0 || i >= n) return hide()
    if (i !== last) {
      last = i
      hl(i)
      const rows = vis.map(s => {
        const v = s.data[i]
        return `<div class="tip-row"><span class="sw" style="background:${s.color}"></span><span class="tip-name">${esc(s.name || '数值')}</span><span class="tip-v">${v == null ? '—' : esc(fmtV(v, c.unit))}</span></div>`
      })
      if (stacked) {
        const tot = vis.reduce((a, s) => a + (s.data[i] || 0), 0)
        rows.push(`<div class="tip-row total"><span class="tip-name">合计</span><span class="tip-v">${esc(fmtV(tot, c.unit))}</span></div>`)
      }
      tip.innerHTML = `<div class="tip-head">${esc(labels[i])}</div>${rows.join('')}`
      tip.hidden = false
    }
    placeTip(plot, tip, px, py)
  }
  const hide = () => {
    last = -1
    hl(-1)
    tip.hidden = true
  }
  svg.addEventListener('pointermove', show)
  svg.addEventListener('pointerdown', show)
  svg.addEventListener('pointerleave', ev => { if ((ev as PointerEvent).pointerType === 'mouse') hide() })
}

function placeTip(plot: HTMLElement, tip: HTMLElement, px: number, py: number) {
  const W = plot.clientWidth
  const tw = tip.offsetWidth, th = tip.offsetHeight
  let left = px + 14
  if (left + tw > W) left = Math.max(0, px - tw - 14)
  let top = py - th / 2
  top = Math.max(0, Math.min(top, plot.clientHeight - th))
  tip.style.left = left + 'px'
  tip.style.top = top + 'px'
}

function arcPath(cx: number, cy: number, r: number, r0: number, a0: number, a1: number) {
  const large = a1 - a0 > Math.PI ? 1 : 0
  const p = (rad: number, a: number) => `${(cx + rad * Math.sin(a)).toFixed(2)},${(cy - rad * Math.cos(a)).toFixed(2)}`
  if (a1 - a0 >= Math.PI * 2 - 1e-6) {
    // 整圆：分两半画
    const m = a0 + Math.PI
    return r0 > 0
      ? `M${p(r, a0)}A${r},${r} 0 1 1 ${p(r, m)}A${r},${r} 0 1 1 ${p(r, a0)}M${p(r0, a0)}A${r0},${r0} 0 1 0 ${p(r0, m)}A${r0},${r0} 0 1 0 ${p(r0, a0)}Z`
      : `M${p(r, a0)}A${r},${r} 0 1 1 ${p(r, m)}A${r},${r} 0 1 1 ${p(r, a0)}Z`
  }
  return r0 > 0
    ? `M${p(r, a0)}A${r},${r} 0 ${large} 1 ${p(r, a1)}L${p(r0, a1)}A${r0},${r0} 0 ${large} 0 ${p(r0, a0)}Z`
    : `M${cx},${cy}L${p(r, a0)}A${r},${r} 0 ${large} 1 ${p(r, a1)}Z`
}

function pieSlices(c: ChartC) {
  const s = arr(c.series)[0]
  const data = s ? arr(s.data).slice(0, 500).map(v => num(v)) : []
  const xs = arr(c.x).map(String)
  return data.map((v, i) => ({ i, label: xs[i] ?? `第 ${i + 1} 项`, v: v != null && v > 0 ? v : 0, color: COLORS[PALETTE[i % PALETTE.length]] }))
}

function drawPie(plot: HTMLElement, c: ChartC, ctx: Ctx, W: number) {
  const slices = pieSlices(c).filter(s => !ctx.view.hidden.includes(s.i) && s.v > 0)
  const total = slices.reduce((a, s) => a + s.v, 0)
  const D = Math.min(W, ctx.compact ? 200 : 220)
  const R = D / 2 - 4, r0 = c.kind === 'donut' ? R * 0.62 : 0
  const cx = D / 2, cy = D / 2
  let a = 0
  let out = ''
  slices.forEach(s => {
    const a1 = a + (s.v / total) * Math.PI * 2
    out += `<path d="${arcPath(cx, cy, R, r0, a, a1)}" fill="${s.color}" class="slice" data-i="${s.i}" stroke="var(--bg)" stroke-width="${slices.length > 1 ? 1.5 : 0}"/>`
    a = a1
  })
  if (!slices.length) out += `<circle cx="${cx}" cy="${cy}" r="${R}" fill="none" class="grid"/>`
  if (r0 > 0) {
    out += `<text x="${cx}" y="${cy - 2}" text-anchor="middle" class="pie-total">${esc(shortNum(total))}</text>`
    out += `<text x="${cx}" y="${cy + 16}" text-anchor="middle" class="tick">${esc(c.unit ? '合计 · ' + c.unit : '合计')}</text>`
  }
  plot.innerHTML = SVG(D, D, out, c.title || '图表') + '<div class="chart-tip" hidden></div>'
  plot.style.width = D + 'px'
  const svg = plot.querySelector('svg')!
  const tip = plot.querySelector<HTMLElement>('.chart-tip')!
  const show = (ev: PointerEvent) => {
    const el = (ev.target as Element).closest<SVGElement>('.slice')
    svg.querySelectorAll('.slice.on').forEach(x => x.classList.remove('on'))
    if (!el) { tip.hidden = true; return }
    el.classList.add('on')
    const s = slices.find(x => x.i === Number(el.dataset.i))!
    tip.innerHTML = `<div class="tip-row"><span class="sw" style="background:${s.color}"></span><span class="tip-name">${esc(s.label)}</span></div><div class="tip-row"><span class="tip-v">${esc(fmtV(s.v, c.unit))}</span><span class="tip-pct">${((s.v / total) * 100).toFixed(1)}%</span></div>`
    tip.hidden = false
    const r = svg.getBoundingClientRect()
    placeTip(plot, tip, ev.clientX - r.left, ev.clientY - r.top)
  }
  svg.addEventListener('pointermove', show)
  svg.addEventListener('pointerdown', show)
  svg.addEventListener('pointerleave', ev => {
    if ((ev as PointerEvent).pointerType !== 'mouse') return
    tip.hidden = true
    svg.querySelectorAll('.slice.on').forEach(x => x.classList.remove('on'))
  })
}

// ---------------- 组件 ----------------

function legendHtml(c: ChartC, ctx: Ctx): string {
  if (isPie(c)) {
    const slices = pieSlices(c)
    const total = slices.filter(s => !ctx.view.hidden.includes(s.i)).reduce((a, s) => a + s.v, 0)
    return `<div class="legend pie">${slices.map(s => {
      const off = ctx.view.hidden.includes(s.i)
      return `<button class="lg${off ? ' off' : ''}" data-ua="lg" data-i="${s.i}"><span class="sw" style="background:${s.color}"></span><span class="lg-name">${esc(s.label)}</span><span class="lg-v">${esc(fmtV(s.v, c.unit))}</span><span class="lg-pct">${off || !total ? '' : ((s.v / total) * 100).toFixed(1) + '%'}</span></button>`
    }).join('')}</div>`
  }
  const ss = seriesOf(c)
  if (ss.length < 2) return ''
  return `<div class="legend">${ss.map(s => `<button class="lg${ctx.view.hidden.includes(s.idx) ? ' off' : ''}" data-ua="lg" data-i="${s.idx}"><span class="sw" style="background:${s.color}"></span><span class="lg-name">${esc(s.name)}</span></button>`).join('')}</div>`
}

export const chart: Kind = {
  render(c: ChartC, ctx) {
    const unit = !isPie(c) && c.unit ? `<div class="chart-unit">单位：${esc(c.unit)}</div>` : ''
    if (isPie(c)) return `<div class="pie-wrap"><div class="chart-plot" data-chart></div>${legendHtml(c, ctx)}</div>`
    return `${legendHtml(c, ctx)}${unit}<div class="chart-plot" data-chart></div>`
  },
  act(ua, t, ctx) {
    if (ua !== 'lg') return
    const i = Number(t.dataset.i)
    const h = ctx.view.hidden
    const k = h.indexOf(i)
    if (k >= 0) h.splice(k, 1)
    else {
      // 至少留一项
      const c = ctx.ui.component as ChartC
      const total = isPie(c) ? pieSlices(c).length : seriesOf(c).length
      if (total - h.length <= 1) return
      h.push(i)
    }
    return 'r'
  },
  after(root, ctx) {
    const plot = root.querySelector<HTMLElement>('[data-chart]')
    if (!plot) return
    const draw = () => {
      const c = ctx.ui.component as ChartC
      const host = isPie(c) ? root.querySelector<HTMLElement>('.pie-wrap') || plot : plot
      const W = Math.floor(host.clientWidth)
      if (!W || String(W) === plot.dataset.w) return
      plot.dataset.w = String(W)
      if (isPie(c)) drawPie(plot, c, ctx, W)
      else drawCartesian(plot, c, ctx, W)
    }
    draw()
    if (typeof ResizeObserver !== 'undefined') {
      const ro = new ResizeObserver(() => { if (plot.isConnected) draw() })
      ro.observe(isPie(ctx.ui.component as ChartC) ? root.querySelector('.pie-wrap') || plot : plot)
      ;(root as any)._ro?.disconnect()
      ;(root as any)._ro = ro
    }
  },
}
