// 看图 / 看视频（docs/renderer.md「查看器」）：点对话里的图片、SVG、流程图、视频，全屏查看。
// 可缩放（双指、滚轮、双击）、拖动、左右滑动切换同一条消息里的多张，保存，下滑或点一下关闭。
import { icon } from './icons'
import './viewer.css'

type Item =
  | { kind: 'image'; el: HTMLElement; src: string; attId: string; name: string }
  | { kind: 'video'; el: HTMLElement; attId: string; name: string; mime: string; size: number }

interface Deps {
  post: (o: unknown) => void
  /** 已经拿到的附件图片（data URL） */
  image: (id: string) => string | undefined
  /** 把流程图重新画成不用 HTML 标签的 SVG（WebKit 把带 foreignObject 的 SVG 画进 canvas 后不让导出） */
  plainMermaid: (code: string) => Promise<string>
}

let deps: Deps
/** 拿到原图的附件 */
const fullImages = new Map<string, string>()
const askedFull = new Set<string>()
/** 视频：分块到达的数据、生成的 blob 地址 */
const mediaParts = new Map<string, Uint8Array[]>()
const mediaUrls = new Map<string, string>()
const mediaErr = new Map<string, string>()

/** 对话里直接播放的视频大小上限 */
export const VIDEO_INLINE_MAX = 50 << 20

export function initViewer(d: Deps) {
  deps = d
}

// ---------------- 对话里能点开的元素 ----------------

/** 渲染后给 Markdown 图片、SVG、流程图标上可查看。 */
export function markViewable(root: HTMLElement) {
  root.querySelectorAll<HTMLImageElement>('.md img, .svg-out img, .mermaid-out img').forEach(i => {
    if (!i.dataset.view) i.dataset.view = 'img'
  })
}

function collect(container: ParentNode): Item[] {
  const out: Item[] = []
  container.querySelectorAll<HTMLElement>('[data-view]').forEach(el => {
    const v = el.dataset.view
    if (v === 'att') {
      const img = el.querySelector('img')
      out.push({ kind: 'image', el, src: img?.getAttribute('src') || '', attId: el.dataset.id || '', name: el.dataset.name || '' })
    } else if (v === 'video') {
      out.push({ kind: 'video', el, attId: el.dataset.id || '', name: el.dataset.name || '', mime: el.dataset.mime || 'video/mp4', size: Number(el.dataset.size || 0) })
    } else if (v === 'img') {
      const src = (el as HTMLImageElement).getAttribute('src') || ''
      if (!src) return
      const name = el.closest('.mermaid-out') ? '流程图' : el.closest('.svg-out') ? 'SVG 图片' : (el as HTMLImageElement).alt || '图片'
      out.push({ kind: 'image', el, src, attId: '', name })
    }
  })
  return out
}

/** 点了一个可查看的元素：同一条消息（或同一个工具步骤）里的图片视频一起，从它开始看。 */
export function openFrom(el: HTMLElement) {
  const container = el.closest('.step') || el.closest('.msg') || document
  const items = collect(container)
  const i = items.findIndex(x => x.el === el)
  if (i < 0) return
  open(items, i)
}

// ---------------- 宿主送来的数据 ----------------

/** setImage 时调用：查看器正在等原图就换上。 */
export function onImage(id: string, url: string) {
  if (askedFull.has(id)) {
    askedFull.delete(id)
    fullImages.set(id, url)
  }
  if (!view) return
  view.slides.forEach((s, i) => {
    const it = view!.items[i]
    if (it.kind === 'image' && it.attId === id && s.img && (fullImages.get(id) || !s.img.getAttribute('src'))) {
      s.img.src = fullImages.get(id) || url
      s.el.classList.remove('loading')
    }
  })
}

export function mediaChunk(id: string, b64: string, done: boolean) {
  id = String(id || '')
  let parts = mediaParts.get(id)
  if (!parts) mediaParts.set(id, (parts = []))
  if (b64) {
    const bin = atob(b64)
    const u = new Uint8Array(bin.length)
    for (let i = 0; i < bin.length; i++) u[i] = bin.charCodeAt(i)
    parts.push(u)
  }
  if (!done) return
  mediaParts.delete(id)
  const it = view?.items.find(x => x.kind === 'video' && x.attId === id) as Extract<Item, { kind: 'video' }> | undefined
  const url = URL.createObjectURL(new Blob(parts as BlobPart[], { type: it?.mime || 'video/mp4' }))
  mediaUrls.set(id, url)
  // 只留最近 3 个视频
  while (mediaUrls.size > 3) {
    const k = mediaUrls.keys().next().value as string
    URL.revokeObjectURL(mediaUrls.get(k)!)
    mediaUrls.delete(k)
  }
  fillVideos()
}

export function mediaFailed(id: string, reason: string) {
  id = String(id || '')
  mediaParts.delete(id)
  mediaErr.set(id, String(reason || '视频加载失败'))
  fillVideos()
}

// ---------------- 查看器 ----------------

interface Slide { el: HTMLElement; img?: HTMLImageElement; video?: HTMLVideoElement; s: number; x: number; y: number }
interface View { items: Item[]; slides: Slide[]; index: number; root: HTMLElement; track: HTMLElement; counter: HTMLElement; name: HTMLElement }
let view: View | null = null

function fmtSize(n: number) {
  if (n >= 1 << 20) return (n / (1 << 20)).toFixed(1) + ' MB'
  if (n >= 1024) return (n / 1024).toFixed(0) + ' KB'
  return n + ' B'
}

function escText(s: string) {
  const d = document.createElement('div')
  d.textContent = s
  return d.innerHTML
}

function open(items: Item[], index: number) {
  close(true)
  const root = document.createElement('div')
  root.className = 'viewer'
  root.setAttribute('role', 'dialog')
  root.setAttribute('aria-label', '查看图片')
  const many = items.length > 1
  root.innerHTML = `<div class="vw-bg"></div><div class="vw-track"></div>
    <div class="vw-bar"><button class="vw-btn" data-vw="close" aria-label="关闭" title="关闭">${icon('x')}</button><div class="vw-title"><span class="vw-name"></span><span class="vw-count"></span></div><button class="vw-btn" data-vw="save" aria-label="保存" title="保存">${icon('download')}</button></div>
    ${many ? `<button class="vw-nav prev" data-vw="prev" aria-label="上一张">${icon('chevronLeft')}</button><button class="vw-nav next" data-vw="next" aria-label="下一张">${icon('chevronRight')}</button>` : ''}`
  const track = root.querySelector<HTMLElement>('.vw-track')!
  const slides: Slide[] = items.map((it, i) => {
    const el = document.createElement('div')
    el.className = 'vw-slide'
    el.style.left = i * 100 + '%'
    const sl: Slide = { el, s: 1, x: 0, y: 0 }
    if (it.kind === 'image') {
      const img = document.createElement('img')
      img.alt = it.name
      img.draggable = false
      const src = it.attId ? fullImages.get(it.attId) || it.src || deps.image(it.attId) || '' : it.src
      // 矢量图（SVG、流程图）放大到撑满，位图按原尺寸、超出才缩小
      if (/^data:image\/svg\+xml/.test(src)) img.onload = () => fitVector(el, img)
      if (src) img.src = src
      else el.classList.add('loading')
      el.appendChild(img)
      sl.img = img
    } else {
      el.classList.add('video')
    }
    track.appendChild(el)
    return sl
  })
  document.body.appendChild(root)
  document.documentElement.classList.add('vw-open')
  view = { items, slides, index, root, track, counter: root.querySelector('.vw-count')!, name: root.querySelector('.vw-name')! }
  bind(root)
  go(index, false)
  requestAnimationFrame(() => root.classList.add('show'))
}

function close(now = false) {
  const v = view
  if (!v) return
  view = null
  v.slides.forEach(s => s.video?.pause())
  document.documentElement.classList.remove('vw-open')
  document.removeEventListener('keydown', onKey)
  if (now) v.root.remove()
  else {
    v.root.classList.remove('show')
    setTimeout(() => v.root.remove(), 200)
  }
}

function go(i: number, animate = true) {
  const v = view
  if (!v) return
  const n = v.items.length
  i = Math.max(0, Math.min(n - 1, i))
  if (i !== v.index) {
    const old = v.slides[v.index]
    old.video?.pause()
    reset(old)
  }
  v.index = i
  v.track.style.transition = animate ? 'transform .25s ease' : 'none'
  v.track.style.transform = `translateX(${-i * 100}%)`
  v.counter.textContent = n > 1 ? `${i + 1} / ${n}` : ''
  v.name.textContent = v.items[i].name
  v.root.querySelector<HTMLElement>('.vw-nav.prev')?.toggleAttribute('disabled', i === 0)
  v.root.querySelector<HTMLElement>('.vw-nav.next')?.toggleAttribute('disabled', i === n - 1)
  // 当前与相邻的先加载
  for (const k of [i, i + 1, i - 1]) if (k >= 0 && k < n) load(k)
}

function load(i: number) {
  const v = view!
  const it = v.items[i]
  if (it.kind === 'image') {
    if (it.attId && !fullImages.has(it.attId) && !askedFull.has(it.attId)) {
      askedFull.add(it.attId)
      deps.post({ type: 'needImage', id: it.attId, thumb: false })
    }
    return
  }
  if (!mediaUrls.has(it.attId) && !mediaParts.has(it.attId) && !mediaErr.has(it.attId) && i === v.index) {
    mediaParts.set(it.attId, [])
    deps.post({ type: 'needMedia', id: it.attId })
  }
  fillVideos()
}

/** 视频格子：加载中 / 失败 / 播放器。 */
function fillVideos() {
  const v = view
  if (!v) return
  v.items.forEach((it, i) => {
    if (it.kind !== 'video') return
    const s = v.slides[i]
    const url = mediaUrls.get(it.attId)
    const err = mediaErr.get(it.attId)
    if (url) {
      if (!s.video) {
        s.el.innerHTML = ''
        const vd = document.createElement('video')
        vd.controls = true
        vd.playsInline = true
        vd.preload = 'metadata'
        vd.src = url
        s.el.appendChild(vd)
        s.video = vd
      }
    } else if (err) {
      s.el.innerHTML = `<div class="vw-msg">${icon('alert')}<span>${escText(err)}</span><button class="vw-chip" data-vw="retry">重试</button></div>`
    } else if (mediaParts.has(it.attId)) {
      s.el.innerHTML = `<div class="vw-msg"><span class="vw-spin"></span><span>正在加载视频（${fmtSize(it.size)}）</span></div>`
    } else {
      s.el.innerHTML = `<div class="vw-msg">${icon('video')}<span>${escText(it.name)}</span></div>`
    }
  })
}

function fitVector(box: HTMLElement, img: HTMLImageElement) {
  const w = img.naturalWidth || 800
  const h = img.naturalHeight || 600
  const k = Math.min((box.clientWidth * 0.92) / w, (box.clientHeight * 0.86) / h)
  if (k > 1) {
    img.style.width = Math.round(w * k) + 'px'
    img.style.height = Math.round(h * k) + 'px'
  }
}

// ---------------- 缩放与手势 ----------------

function apply(s: Slide, animate = false) {
  const t = s.img
  if (!t) return
  t.style.transition = animate ? 'transform .2s ease' : 'none'
  t.style.transform = `translate(${s.x}px, ${s.y}px) scale(${s.s})`
}

function reset(s: Slide, animate = false) {
  s.s = 1
  s.x = 0
  s.y = 0
  apply(s, animate)
}

/** 平移范围：放大后的图不离开视口。 */
function clamp(s: Slide) {
  if (!s.img) return
  const w = s.img.clientWidth * s.s
  const h = s.img.clientHeight * s.s
  const vw = s.el.clientWidth
  const vh = s.el.clientHeight
  const mx = Math.max(0, (w - vw) / 2)
  const my = Math.max(0, (h - vh) / 2)
  s.x = Math.max(-mx, Math.min(mx, s.x))
  s.y = Math.max(-my, Math.min(my, s.y))
}

const MAX_SCALE = 8

/** 以视口里的点 (px, py) 为中心缩放到 ns。 */
function zoomAt(s: Slide, ns: number, px: number, py: number) {
  ns = Math.max(1, Math.min(MAX_SCALE, ns))
  const r = s.el.getBoundingClientRect()
  const cx = px - r.left - r.width / 2
  const cy = py - r.top - r.height / 2
  s.x = cx - (cx - s.x) * (ns / s.s)
  s.y = cy - (cy - s.y) * (ns / s.s)
  s.s = ns
  if (ns === 1) {
    s.x = 0
    s.y = 0
  }
  clamp(s)
}

function onKey(e: KeyboardEvent) {
  if (!view) return
  const s = view.slides[view.index]
  if (e.key === 'Escape') close()
  else if (e.key === 'ArrowLeft') go(view.index - 1)
  else if (e.key === 'ArrowRight') go(view.index + 1)
  else if ((e.key === '+' || e.key === '=') && s.img) { zoomAt(s, s.s * 1.5, innerWidth / 2, innerHeight / 2); apply(s, true) }
  else if (e.key === '-' && s.img) { zoomAt(s, s.s / 1.5, innerWidth / 2, innerHeight / 2); apply(s, true) }
  else return
  e.preventDefault()
}

function bind(root: HTMLElement) {
  document.addEventListener('keydown', onKey)
  const bg = root.querySelector<HTMLElement>('.vw-bg')!
  const pts = new Map<number, { x: number; y: number }>()
  let start: { x: number; y: number; t: number; sx: number; sy: number } | null = null
  let pinch: { d: number; s: number; mx: number; my: number; sx: number; sy: number } | null = null
  let mode: '' | 'pan' | 'swipe' | 'down' | 'pinch' = ''
  let moved = false
  let lastTap = { t: 0, x: 0, y: 0 }
  let tapTimer = 0
  const compact = () => document.documentElement.dataset.compact === '1'

  root.addEventListener('click', e => {
    const b = (e.target as HTMLElement).closest<HTMLElement>('[data-vw]')
    if (!b || !view) return
    e.stopPropagation()
    switch (b.dataset.vw) {
      case 'close': close(); break
      case 'prev': go(view.index - 1); break
      case 'next': go(view.index + 1); break
      case 'save': save(view.items[view.index]); break
      case 'retry': {
        const it = view.items[view.index]
        if (it.kind === 'video') { mediaErr.delete(it.attId); load(view.index) }
        break
      }
    }
  })

  root.addEventListener('wheel', e => {
    if (!view) return
    const s = view.slides[view.index]
    if (!s.img) return
    e.preventDefault()
    // 触控板双指捏合会带 ctrlKey
    const k = e.ctrlKey ? 0.01 : 0.002
    zoomAt(s, s.s * Math.exp(-e.deltaY * k), e.clientX, e.clientY)
    apply(s)
  }, { passive: false })

  const stage = root.querySelector<HTMLElement>('.vw-track')!
  stage.addEventListener('pointerdown', e => {
    if (!view || (e.target as HTMLElement).closest('video, [data-vw]')) return
    stage.setPointerCapture(e.pointerId)
    pts.set(e.pointerId, { x: e.clientX, y: e.clientY })
    const s = view.slides[view.index]
    if (pts.size === 1) {
      start = { x: e.clientX, y: e.clientY, t: Date.now(), sx: s.x, sy: s.y }
      mode = ''
      moved = false
    } else if (pts.size === 2 && s.img) {
      const [a, b] = [...pts.values()]
      pinch = { d: Math.hypot(a.x - b.x, a.y - b.y) || 1, s: s.s, mx: (a.x + b.x) / 2, my: (a.y + b.y) / 2, sx: s.x, sy: s.y }
      mode = 'pinch'
      moved = true
      view.track.style.transform = `translateX(${-view.index * 100}%)`
    }
  })

  stage.addEventListener('pointermove', e => {
    if (!view || !pts.has(e.pointerId)) return
    pts.set(e.pointerId, { x: e.clientX, y: e.clientY })
    const s = view.slides[view.index]
    if (mode === 'pinch' && pinch && pts.size >= 2) {
      const [a, b] = [...pts.values()]
      const d = Math.hypot(a.x - b.x, a.y - b.y)
      s.s = pinch.s
      s.x = pinch.sx
      s.y = pinch.sy
      zoomAt(s, pinch.s * (d / pinch.d), pinch.mx, pinch.my)
      // 双指一起移动时跟着平移
      s.x += (a.x + b.x) / 2 - pinch.mx
      s.y += (a.y + b.y) / 2 - pinch.my
      clamp(s)
      apply(s)
      return
    }
    if (!start) return
    const dx = e.clientX - start.x
    const dy = e.clientY - start.y
    if (!mode) {
      if (Math.hypot(dx, dy) < 8) return
      moved = true
      if (s.s > 1.01) mode = 'pan'
      else if (Math.abs(dx) > Math.abs(dy)) mode = 'swipe'
      else if (dy > 0 && compact()) mode = 'down'
      else mode = 'pan'
    }
    if (mode === 'pan') {
      s.x = start.sx + dx
      s.y = start.sy + dy
      clamp(s)
      apply(s)
    } else if (mode === 'swipe') {
      const n = view.items.length
      // 两头拖不动时加阻尼
      const edge = (view.index === 0 && dx > 0) || (view.index === n - 1 && dx < 0)
      view.track.style.transition = 'none'
      view.track.style.transform = `translateX(calc(${-view.index * 100}% + ${edge ? dx / 3 : dx}px))`
    } else if (mode === 'down') {
      const k = Math.max(0, Math.min(1, dy / 400))
      s.el.style.transform = `translate(${dx}px, ${dy}px) scale(${1 - k * 0.3})`
      bg.style.opacity = String(1 - k)
    }
  })

  const end = (e: PointerEvent) => {
    if (!view || !pts.has(e.pointerId)) return
    pts.delete(e.pointerId)
    const s = view.slides[view.index]
    if (mode === 'pinch') {
      if (pts.size === 0) {
        pinch = null
        mode = ''
        start = null
        if (s.s < 1.02) reset(s, true)
      } else {
        // 剩一根手指：接着平移
        const p = [...pts.values()][0]
        start = { x: p.x, y: p.y, t: Date.now(), sx: s.x, sy: s.y }
        mode = 'pan'
        pinch = null
      }
      return
    }
    if (pts.size) return
    const st = start
    start = null
    if (!st) return
    const dx = e.clientX - st.x
    const dy = e.clientY - st.y
    const dt = Date.now() - st.t
    if (mode === 'swipe') {
      const w = view.track.clientWidth || innerWidth
      const fast = Math.abs(dx) / Math.max(dt, 1) > 0.5
      if ((dx < -w * 0.2 || (fast && dx < -30)) && view.index < view.items.length - 1) go(view.index + 1)
      else if ((dx > w * 0.2 || (fast && dx > 30)) && view.index > 0) go(view.index - 1)
      else go(view.index)
    } else if (mode === 'down') {
      if (dy > 120 || dy / Math.max(dt, 1) > 0.6) close()
      else {
        s.el.style.transition = 'transform .2s ease'
        s.el.style.transform = ''
        bg.style.opacity = ''
        setTimeout(() => (s.el.style.transition = ''), 220)
      }
    } else if (!moved && dt < 400) {
      tap(e)
    }
    mode = ''
  }
  stage.addEventListener('pointerup', end)
  stage.addEventListener('pointercancel', end)

  function tap(e: PointerEvent) {
    if (!view) return
    const s = view.slides[view.index]
    const now = Date.now()
    const dbl = now - lastTap.t < 300 && Math.hypot(e.clientX - lastTap.x, e.clientY - lastTap.y) < 30
    lastTap = { t: dbl ? 0 : now, x: e.clientX, y: e.clientY }
    if (dbl) {
      clearTimeout(tapTimer)
      if (!s.img) return
      if (s.s > 1.01) reset(s, true)
      else {
        zoomAt(s, 2.5, e.clientX, e.clientY)
        apply(s, true)
      }
      return
    }
    const onImage = (e.target as HTMLElement).tagName === 'IMG'
    // 手机上点一下关闭（等等看是不是双击）；电脑上点图片外面关闭
    if (compact() || !onImage) {
      clearTimeout(tapTimer)
      tapTimer = window.setTimeout(() => {
        if (!view) return
        if (compact() || !onImage) close()
      }, 280)
    }
  }
}

// ---------------- 保存 ----------------

function stamp() {
  const d = new Date()
  const p = (n: number) => String(n).padStart(2, '0')
  return `${d.getFullYear()}${p(d.getMonth() + 1)}${p(d.getDate())}-${p(d.getHours())}${p(d.getMinutes())}${p(d.getSeconds())}`
}

function toast(text: string) {
  if (!view) return
  view.root.querySelector('.vw-toast')?.remove()
  const t = document.createElement('div')
  t.className = 'vw-toast'
  t.textContent = text
  view.root.appendChild(t)
  setTimeout(() => t.remove(), 2200)
}

async function save(it: Item) {
  if (it.attId) {
    deps.post({ type: 'download', id: it.attId, name: it.name })
    return
  }
  if (it.kind !== 'image') return
  const m = /^data:(image\/(png|jpeg|gif|webp));base64,(.*)$/s.exec(it.src)
  if (m) {
    const ext = m[2] === 'jpeg' ? 'jpg' : m[2]
    deps.post({ type: 'saveImage', name: `limon-${stamp()}.${ext}`, mime: m[1], data: m[3] })
    return
  }
  // SVG、流程图：按高清转成 PNG
  const shown = it.el as HTMLImageElement
  let data = ''
  try {
    data = await toPng(it.src, shown)
  } catch (e) {
    const blk = it.el.closest<HTMLElement>('.mermaid-block')
    if (blk) {
      try {
        const svg = await deps.plainMermaid(decodeURIComponent(blk.dataset.code || ''))
        data = await toPng('data:image/svg+xml;base64,' + btoa(unescape(encodeURIComponent(svg))), shown)
      } catch (e2) { /* 下面提示 */ }
    }
  }
  if (data) deps.post({ type: 'saveImage', name: `limon-${stamp()}.png`, mime: 'image/png', data })
  else toast('这张图没法转成 PNG')
}

function toPng(src: string, shown: HTMLImageElement): Promise<string> {
  return new Promise((resolve, reject) => {
    const img = new Image()
    img.onload = () => {
      try {
        let w = img.naturalWidth || shown.clientWidth || 800
        let h = img.naturalHeight || shown.clientHeight || 600
        // 矢量图：长边放大到至少 2048，最多 8192
        const k = Math.min(Math.max(1, 2048 / Math.max(w, h)), 8192 / Math.max(w, h))
        w = Math.round(w * k)
        h = Math.round(h * k)
        const c = document.createElement('canvas')
        c.width = w
        c.height = h
        const ctx = c.getContext('2d')!
        // 透明底的图按对话里看到的底色存（深色主题下的流程图是浅色字）
        ctx.fillStyle = getComputedStyle(document.body).backgroundColor || '#ffffff'
        ctx.fillRect(0, 0, w, h)
        ctx.drawImage(img, 0, 0, w, h)
        resolve(c.toDataURL('image/png').split(',', 2)[1])
      } catch (e) {
        reject(e)
      }
    }
    img.onerror = reject
    img.src = src
  })
}
