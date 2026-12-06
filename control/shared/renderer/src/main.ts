// Limon 对话渲染器（docs/renderer.md）。六个客户端共用。
import mascotSvg from '../../../../assets/brand/limon-mascot.svg?raw'
import MarkdownIt from 'markdown-it'
import texmath from 'markdown-it-texmath'
import katex from 'katex'
import hljs from 'highlight.js/lib/common'
import DOMPurify from 'dompurify'
import 'katex/dist/katex.min.css'
import './style.css'
import { icon } from './icons'
import { initUi, setCompact, uiSlot, beforeListRender, mountUis, uiAnswerFailed, fromUiMark, type UiBlock, type UiAnswerRef } from './ui'

// ---------------- 类型 ----------------

interface Attachment { id: string; name: string; mime: string; size: number }
interface ToolCall { id: string; name: string; arguments: string; summary: string; worker_id?: string }
interface Message {
  id: string; session_id: string; seq: number
  role: 'user' | 'assistant' | 'tool' | 'compaction' | 'notice'
  text: string; reasoning: string; tool_calls: ToolCall[]; tool_call_id: string; tool_name: string
  worker_id?: string; ok: boolean; attachments: Attachment[]; created_at: number; queued?: boolean
  refs?: { worker_id: string; path: string; is_dir: boolean }[]
  delivered?: { attachment_id: string; worker_id: string; path: string; ok: boolean; error: string }[]
  /** show_ui 工具结果上的交互组件（docs/ui-components.md） */
  ui?: UiBlock | null
  /** 用户在组件上作答产生的用户消息 */
  ui_answer?: UiAnswerRef | null
}
interface ConfirmInfo { id: string; kind: string; tool: string; worker_id?: string; summary: string; reason: string; expires_at: number }
type SessionEvent =
  | { kind: 'run_started'; run_id: string }
  | { kind: 'text_delta'; run_id: string; text: string }
  | { kind: 'reasoning_delta'; run_id: string; text: string }
  | { kind: 'tool_call'; run_id: string; call: ToolCall }
  | { kind: 'tool_result'; run_id: string; call_id: string; ok: boolean; summary: string }
  | { kind: 'message'; message: Message }
  | { kind: 'confirm'; run_id: string; confirm: ConfirmInfo }
  | { kind: 'confirm_resolved'; confirm_id: string; approved: boolean; by: string }
  | { kind: 'run_finished'; run_id: string; status: string; error: string }

// ---------------- 与宿主通信 ----------------

function post(obj: unknown) {
  const s = JSON.stringify(obj)
  const w = window as any
  try {
    if (w.webkit?.messageHandlers?.limon) return w.webkit.messageHandlers.limon.postMessage(s)
    if (w.chrome?.webview) return w.chrome.webview.postMessage(s)
    if (w.LimonAndroid) return w.LimonAndroid.postMessage(s)
    if (w.limonHarmony) return w.limonHarmony.postMessage(s)
    // 网页聊天：渲染器在同源的 iframe 里
    if (window.parent !== window) return window.parent.postMessage({ limonRenderer: s }, location.origin)
  } catch (e) { /* 宿主不在 */ }
  console.log('post', s)
}

// ---------------- Markdown ----------------

const md: any = new MarkdownIt({ html: true, linkify: true, breaks: false, typographer: false })
md.use(texmath, { engine: katex, delimiters: ['dollars', 'brackets'], katexOptions: { throwOnError: false, output: 'html' } })

const defaultLink = md.renderer.rules.link_open || ((t, i, o, _e, s) => s.renderToken(t, i, o))
md.renderer.rules.link_open = (tokens, idx, opts, env, self) => {
  tokens[idx].attrSet('data-link', tokens[idx].attrGet('href') || '')
  tokens[idx].attrSet('href', '#')
  return defaultLink(tokens, idx, opts, env, self)
}

md.renderer.rules.fence = (tokens, idx) => {
  const t = tokens[idx]
  const lang = (t.info || '').trim().split(/\s+/)[0].toLowerCase()
  const code = t.content
  const enc = encodeURIComponent(code)
  if (lang === 'mermaid') {
    return `<div class="block mermaid-block" data-code="${enc}"><div class="block-head"><span>流程图</span><span class="block-actions">${btn('toggle', '源码')}${btn('copy', '复制')}</span></div><div class="mermaid-out">正在绘制…</div><pre class="src" hidden><code>${esc(code)}</code></pre></div>`
  }
  if (lang === 'svg' || (lang === 'xml' && code.trim().startsWith('<svg'))) {
    const clean = DOMPurify.sanitize(code, { USE_PROFILES: { svg: true, svgFilters: true } })
    const url = 'data:image/svg+xml;base64,' + b64(clean)
    return `<div class="block svg-block" data-code="${enc}"><div class="block-head"><span>SVG</span><span class="block-actions">${btn('toggle', '源码')}${btn('copy', '复制')}</span></div><div class="svg-out"><img src="${url}" alt="SVG"></div><pre class="src" hidden><code>${esc(code)}</code></pre></div>`
  }
  if (lang === 'html') {
    return `<div class="block html-block" data-code="${enc}"><div class="block-head"><span>HTML 预览</span><span class="block-actions">${btn('toggle', '源码')}${btn('copy', '复制')}</span></div><div class="html-out"></div><pre class="src" hidden><code class="hljs">${hl(code, 'html')}</code></pre></div>`
  }
  return `<div class="block code-block" data-code="${enc}"><div class="block-head"><span>${esc(lang || '代码')}</span><span class="block-actions">${btn('copy', '复制')}</span></div><pre><code class="hljs">${hl(code, lang)}</code></pre></div>`
}

function btn(act: string, label: string) {
  return `<button class="mini" data-act="${act}">${label}</button>`
}

function hl(code: string, lang: string) {
  try {
    if (lang && hljs.getLanguage(lang)) return hljs.highlight(code, { language: lang, ignoreIllegals: true }).value
    if (code.length < 20000) return hljs.highlightAuto(code).value
  } catch (e) { /* 原样显示 */ }
  return esc(code)
}

function esc(s: string) {
  return s.replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]!))
}

function b64(s: string) {
  return btoa(unescape(encodeURIComponent(s)))
}

const mdCache = new Map<string, string>()
function renderMd(text: string): string {
  const hit = mdCache.get(text)
  if (hit !== undefined) return hit
  const raw = md.render(text)
  const html = DOMPurify.sanitize(raw, {
    ADD_ATTR: ['data-code', 'data-act', 'data-link', 'target'],
    ADD_TAGS: ['semantics', 'annotation'],
    FORBID_TAGS: ['style', 'iframe', 'form', 'input', 'object', 'embed'],
  })
  if (mdCache.size > 400) mdCache.clear()
  mdCache.set(text, html)
  return html
}

/** 处理渲染后需要异步完成的块：mermaid、html 预览。 */
let mermaidReady: Promise<any> | null = null
function enhance(root: HTMLElement) {
  root.querySelectorAll<HTMLElement>('.mermaid-block:not([data-done])').forEach(async el => {
    el.dataset.done = '1'
    const code = decodeURIComponent(el.dataset.code || '')
    const out = el.querySelector<HTMLElement>('.mermaid-out')!
    try {
      if (!mermaidReady) {
        mermaidReady = import('mermaid').then(m => {
          m.default.initialize({ startOnLoad: false, securityLevel: 'strict', theme: state.theme.dark ? 'dark' : 'default', fontFamily: 'inherit' })
          return m.default
        })
      }
      const mermaid = await mermaidReady
      const { svg } = await mermaid.render('m' + Math.random().toString(36).slice(2), code)
      out.innerHTML = `<img src="data:image/svg+xml;base64,${b64(svg)}" alt="流程图">`
    } catch (e) {
      out.innerHTML = `<div class="err">流程图语法有误，显示源码</div>`
      el.querySelector('.src')?.removeAttribute('hidden')
    }
  })
  root.querySelectorAll<HTMLElement>('.html-block:not([data-done])').forEach(el => {
    el.dataset.done = '1'
    const code = decodeURIComponent(el.dataset.code || '')
    const f = document.createElement('iframe')
    f.setAttribute('sandbox', 'allow-scripts')
    f.setAttribute('referrerpolicy', 'no-referrer')
    const csp = `<meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src data:; font-src data:">`
    f.srcdoc = csp + code
    el.querySelector('.html-out')!.appendChild(f)
  })
  root.querySelectorAll<HTMLImageElement>('img[data-att]:not([src])').forEach(img => needImage(img.dataset.att!, img.dataset.thumb === '1'))
}

/** requestAnimationFrame，窗口被遮挡（WebKit 暂停 rAF）时用定时器兜底。 */
function frame(cb: () => void) {
  let done = false
  const run = () => { if (!done) { done = true; cb() } }
  requestAnimationFrame(run)
  setTimeout(run, 80)
}

// ---------------- 状态 ----------------

const state = {
  theme: { dark: false, platform: 'macos', fontSize: 15, compact: false },
  workers: {} as Record<string, string>,
  messages: [] as Message[],
  hasMore: false,
  busy: false,
  run: null as null | { id: string; text: string; reasoning: string },
  running: new Map<string, 'running' | 'ok' | 'fail'>(),
  confirms: [] as { info: ConfirmInfo; resolved?: { approved: boolean; by: string } }[],
  images: new Map<string, string>(),
  requested: new Set<string>(),
  error: '',
  expanded: new Set<string>(),
  // 回复者：默认是 Limon（柠檬宝宝头像）；会话用了自定义智能体时由宿主 setAssistant 传名字和颜色
  assistant: { name: 'Limon', mascot: true, color: '' } as { name: string; mascot: boolean; color: string },
  /** 最后一条用户消息之后还没有回复内容（流式文字与「思考中」要带上头像） */
  tailNeedsHead: true,
}

const $list = document.getElementById('list')!
const $tail = document.getElementById('tail')!
const $more = document.getElementById('more')!
const $toBottom = document.getElementById('tobottom') as HTMLButtonElement
$toBottom.innerHTML = icon('arrowDown')

function needImage(id: string, thumb: boolean) {
  const key = id + (thumb ? ':t' : '')
  const have = state.images.get(key)
  if (have) {
    document.querySelectorAll<HTMLImageElement>(`img[data-att="${id}"]`).forEach(i => { if ((i.dataset.thumb === '1') === thumb) i.src = have })
    return
  }
  if (state.requested.has(key)) return
  state.requested.add(key)
  post({ type: 'needImage', id, thumb })
}

// ---------------- 渲染 ----------------

const TOOL_TITLES: Record<string, string> = {
  run_command: '执行命令', read_file: '读取文件', write_file: '写入文件', edit_file: '修改文件', list_dir: '列出目录', search_files: '搜索文件',
  move_path: '移动文件', delete_path: '删除', list_displays: '列出显示器', screenshot: '截屏', mouse: '操作鼠标', keyboard: '键盘输入', open: '打开',
  clipboard_read: '读取剪贴板', clipboard_write: '写入剪贴板', system_info: '查看系统信息', list_processes: '查看进程', kill_process: '结束进程', wait: '等待',
  web_fetch: '抓取网页', generate_image: '画图', list_workers: '列出电脑', use_worker: '引用电脑', upload_to_worker: '发送文件到电脑',
}
const TOOL_ICONS: Record<string, string> = {
  run_command: 'terminal', read_file: 'file', write_file: 'filePen', edit_file: 'filePen', list_dir: 'folder', search_files: 'search', move_path: 'move',
  delete_path: 'trash', list_displays: 'monitor', screenshot: 'camera', mouse: 'mouse', keyboard: 'keyboard', open: 'external', clipboard_read: 'clipboard',
  clipboard_write: 'clipboard', system_info: 'cpu', list_processes: 'activity', kill_process: 'x', wait: 'clock', web_fetch: 'globe', generate_image: 'image',
  list_workers: 'monitor', use_worker: 'link', upload_to_worker: 'upload',
}

function toolTitle(name: string) {
  if (TOOL_TITLES[name]) return TOOL_TITLES[name]
  if (name.startsWith('mcp__') || name.startsWith('wmcp__')) return '插件 · ' + name.split('__').slice(2).join('__')
  return name
}

function fmtTime(ms: number) {
  const d = new Date(ms), now = new Date()
  const hm = `${String(d.getHours()).padStart(2, '0')}:${String(d.getMinutes()).padStart(2, '0')}`
  if (d.toDateString() === now.toDateString()) return hm
  const y = new Date(now.getTime() - 86400000)
  if (d.toDateString() === y.toDateString()) return '昨天 ' + hm
  if (d.getFullYear() === now.getFullYear()) return `${d.getMonth() + 1}月${d.getDate()}日 ${hm}`
  return `${d.getFullYear()}年${d.getMonth() + 1}月${d.getDate()}日`
}

function attachmentsHtml(list: Attachment[], large: boolean) {
  if (!list?.length) return ''
  const parts = list.map(a => {
    if (a.mime.startsWith('image/')) {
      const thumb = large ? '0' : '1'
      return `<button class="att-img${large ? ' large' : ''}" data-act="openImage" data-id="${a.id}" data-name="${esc(a.name)}"><img data-att="${a.id}" data-thumb="${thumb}" alt="${esc(a.name)}"></button>`
    }
    return `<button class="att-file" data-act="download" data-id="${a.id}" data-name="${esc(a.name)}">${icon('file')}<span class="att-name">${esc(a.name)}</span><span class="att-size">${fmtSize(a.size)}</span></button>`
  })
  return `<div class="atts">${parts.join('')}</div>`
}

function fmtSize(n: number) {
  if (n >= 1 << 20) return (n / (1 << 20)).toFixed(1) + ' MB'
  if (n >= 1024) return (n / 1024).toFixed(0) + ' KB'
  return n + ' B'
}

interface Step { call: ToolCall; result?: Message }
type Block =
  | { t: 'user'; m: Message }
  | { t: 'text'; m: Message }
  | { t: 'steps'; key: string; steps: Step[] }
  | { t: 'notice'; m: Message }
  | { t: 'compaction'; m: Message }
  | { t: 'images'; m: Message }
  | { t: 'ui'; m: Message; ui: UiBlock }

const SHOW_UI = 'show_ui'

function buildBlocks(msgs: Message[]): Block[] {
  const results = new Map<string, Message>()
  for (const m of msgs) if (m.role === 'tool') results.set(m.tool_call_id, m)
  const out: Block[] = []
  let cur: Extract<Block, { t: 'steps' }> | null = null
  for (const m of msgs) {
    if (m.role === 'tool') {
      // 组件画在这条工具结果的位置；不带 ui 的 show_ui 结果（更新、校验失败）不显示
      if (m.tool_name === SHOW_UI && m.ui && m.ui.id && m.ui.component) {
        cur = null
        out.push({ t: 'ui', m, ui: m.ui })
      }
      continue
    }
    if (m.role === 'assistant') {
      if (m.reasoning || m.text) {
        cur = null
        out.push({ t: 'text', m })
      } else if (m.attachments?.length) {
        cur = null
        out.push({ t: 'images', m })
      }
      const calls = (m.tool_calls || []).filter(c => c.name !== SHOW_UI)
      if (calls.length) {
        if (!cur) {
          cur = { t: 'steps', key: m.id, steps: [] }
          out.push(cur)
        }
        for (const c of calls) cur.steps.push({ call: c, result: results.get(c.id) })
      }
      continue
    }
    cur = null
    if (m.role === 'user') out.push({ t: 'user', m })
    else if (m.role === 'notice') out.push({ t: 'notice', m })
    else if (m.role === 'compaction') out.push({ t: 'compaction', m })
  }
  return out
}

function stepHtml(s: Step, open: boolean) {
  const c = s.call
  let args: any = {}
  try { args = JSON.parse(c.arguments || '{}') } catch (e) { /* 原样 */ }
  const live = state.running.get(c.id)
  const status = s.result ? (s.result.ok ? 'ok' : 'fail') : live === 'running' ? 'running' : live || (state.busy ? 'running' : 'none')
  const st = status === 'ok' ? icon('check') : status === 'fail' ? icon('x') : status === 'running' ? '<span class="spin"></span>' : ''
  const worker = c.worker_id && state.workers[c.worker_id] ? `<span class="chip">${esc(state.workers[c.worker_id])}</span>` : ''
  const summary = (c.summary || '').replace(toolTitle(c.name), '').trim()
  const argsText = Object.keys(args).filter(k => k !== 'worker').length ? JSON.stringify(Object.fromEntries(Object.entries(args).filter(([k]) => k !== 'worker')), null, 2) : ''
  const res = s.result ? s.result.text : ''
  const lines = res.split('\n')
  const shortRes = lines.length > 50 ? lines.slice(0, 50).join('\n') : res
  const imgs = s.result?.attachments?.length ? attachmentsHtml(s.result.attachments, false) : ''
  const body = open
    ? `<div class="step-body">${argsText ? `<div class="kv-label">参数</div><pre class="mono">${esc(argsText)}</pre>` : ''}${res ? `<div class="kv-label">结果</div><pre class="mono">${esc(shortRes)}</pre>${lines.length > 50 ? `<button class="mini" data-act="fullres" data-id="${c.id}">显示全部 ${lines.length} 行</button>` : ''}` : ''}</div>`
    : ''
  return `<div class="step ${status}${open ? ' open' : ''}" data-call="${c.id}">
    <button class="step-head" data-act="step" data-id="${c.id}"><span class="step-icon">${icon(TOOL_ICONS[c.name] || 'puzzle')}</span><span class="step-title">${esc(toolTitle(c.name))}</span>${worker}<span class="step-sum">${esc(summary)}</span><span class="step-st">${st}</span></button>
    ${imgs}${body}</div>`
}

function blockHtml(b: Block, isLastSteps: boolean): string {
  switch (b.t) {
    case 'user': {
      const w = (id: string) => esc(state.workers[id] || '电脑')
      const refs = (b.m.refs || []).map(r => `<span class="ref">${icon(r.is_dir ? 'folder' : 'file')}<span class="ref-w">${w(r.worker_id)}</span><span class="ref-p">${esc(r.path)}</span></span>`).join('')
      const dl = (b.m.delivered || []).map(d => {
        const a = b.m.attachments.find(x => x.id === d.attachment_id)
        return `<div class="delivered ${d.ok ? 'ok' : 'fail'}">${icon(d.ok ? 'check' : 'x')}${esc(a ? a.name : '附件')} ${d.ok ? '已存到' : '没有存到'} ${w(d.worker_id)}${d.ok ? `：<span class="ref-p">${esc(d.path)}</span>` : `（${esc(d.error)}）`}</div>`
      }).join('')
      const fromUi = b.m.ui_answer ? fromUiMark() : ''
      return `<div class="msg user${fromUi ? ' from-ui-msg' : ''}" data-id="${b.m.id}"><div class="bubble">${fromUi}${b.m.text ? `<div class="md">${renderMd(b.m.text)}</div>` : ''}${attachmentsHtml(b.m.attachments, false)}${refs ? `<div class="refs">${refs}</div>` : ''}</div>${dl ? `<div class="dl-list">${dl}</div>` : ''}<div class="meta">${fmtTime(b.m.created_at)}${b.m.queued ? ' · 排队中' : ''}</div></div>`
    }
    case 'text': {
      const r = b.m.reasoning ? `<details class="reasoning"><summary>${icon('sparkle')}思考过程</summary><div class="md">${renderMd(b.m.reasoning)}</div></details>` : ''
      return `<div class="msg assistant" data-id="${b.m.id}">${r}<div class="md">${renderMd(b.m.text)}</div>${attachmentsHtml(b.m.attachments, true)}${b.m.text ? `<div class="actions">${btn2('copymsg', b.m.id, 'copy', '复制')}</div>` : ''}</div>`
    }
    case 'images':
      return `<div class="msg assistant" data-id="${b.m.id}">${attachmentsHtml(b.m.attachments, true)}</div>`
    case 'ui':
      return `<div class="msg assistant ui-msg" data-id="${b.m.id}">${uiSlot(b.ui)}</div>`
    case 'steps': {
      const n = b.steps.length
      const anyOpen = state.expanded.has('g:' + b.key)
      const collapsed = n >= 3 && !anyOpen && !(isLastSteps && state.busy)
      const failed = b.steps.filter(s => s.result && !s.result.ok).length
      if (collapsed) {
        return `<div class="steps"><button class="steps-head" data-act="group" data-id="${b.key}">${icon('list')}执行了 ${n} 个步骤${failed ? `，${failed} 个失败` : ''}<span class="chev">${icon('chevronDown')}</span></button></div>`
      }
      const head = n >= 3 ? `<button class="steps-head open" data-act="group" data-id="${b.key}">${icon('list')}${n} 个步骤<span class="chev">${icon('chevronUp')}</span></button>` : ''
      return `<div class="steps">${head}${b.steps.map(s => stepHtml(s, state.expanded.has(s.call.id))).join('')}</div>`
    }
    case 'notice':
      return `<div class="notice">${esc(b.m.text)}</div>`
    case 'compaction':
      return `<div class="notice">较早的内容已压缩为摘要</div>`
  }
}

const AGENT_COLORS: Record<string, string> = {
  lemon: '#E0C200', green: '#3DB83A', teal: '#14A3A3', blue: '#2A62D6', indigo: '#5B5BD6',
  purple: '#9B51E0', pink: '#E5488A', red: '#E5484D', orange: '#F08C00', gray: '#6B7280',
}

function avatarHtml(extra = ''): string {
  const a = state.assistant
  if (a.mascot) return `<span class="avatar mascot${extra}">${mascotSvg}</span>`
  const c = AGENT_COLORS[a.color] || AGENT_COLORS.lemon
  return `<span class="avatar${extra}" style="background:${c}">${esc(Array.from(a.name || '?')[0] || '?')}</span>`
}

/** 每一轮回复开头的头像与名字。 */
function turnHead(thinking = false): string {
  return `<div class="turn-head${thinking ? ' thinking-head' : ''}">${avatarHtml(thinking ? ' bounce' : '')}<span class="turn-name">${esc(state.assistant.name)}</span>${thinking ? '<span class="thinking"><span></span><span></span><span></span></span>' : ''}</div>`
}

function btn2(act: string, id: string, ic: string, title: string) {
  return `<button class="icon-btn" data-act="${act}" data-id="${id}" title="${title}" aria-label="${title}">${icon(ic)}</button>`
}

let renderQueued = false
function render() {
  if (renderQueued) return
  renderQueued = true
  frame(() => {
    renderQueued = false
    const atBottom = isAtBottom()
    $more.hidden = !state.hasMore
    $more.innerHTML = state.hasMore ? `<button class="mini" data-act="loadMore">加载更早的消息</button>` : ''
    if (!state.messages.length && !state.run && !state.busy) {
      $list.innerHTML = ''
      state.tailNeedsHead = true
    } else {
      const blocks = buildBlocks(state.messages)
      const lastSteps = [...blocks].reverse().find(b => b.t === 'steps')
      let needHead = true
      const focus = beforeListRender()
      $list.innerHTML = blocks
        .map(b => {
          let head = ''
          if (b.t === 'user') needHead = true
          else if (needHead && (b.t === 'text' || b.t === 'images' || b.t === 'steps' || b.t === 'ui')) {
            head = turnHead()
            needHead = false
          }
          return head + blockHtml(b, b === lastSteps)
        })
        .join('')
      mountUis($list, focus)
      state.tailNeedsHead = needHead
    }
    renderTail()
    enhance(document.body)
    if (atBottom) scrollToBottom()
  })
}

function renderTail() {
  let h = ''
  const r = state.run
  const head = state.tailNeedsHead
  if (r && (r.text || r.reasoning)) {
    if (head) h += turnHead()
    h += `<div class="msg assistant live">${r.reasoning ? `<details class="reasoning"${r.text ? '' : ' open'}><summary>${icon('sparkle')}思考过程</summary><div class="md">${renderMd(r.reasoning)}</div></details>` : ''}<div class="md">${renderMd(r.text)}<span class="cursor"></span></div></div>`
  }
  for (const c of state.confirms) {
    const w = c.info.worker_id && state.workers[c.info.worker_id] ? `<span class="chip">${esc(state.workers[c.info.worker_id])}</span>` : ''
    const title = c.info.kind === 'use_worker' ? '引用电脑' : '需要确认'
    const body = `<div class="confirm-title">${icon('shield')}${title}${w}</div><div class="confirm-tool">${esc(c.info.tool)}</div>${c.info.summary ? `<pre class="mono">${esc(c.info.summary)}</pre>` : ''}${c.info.reason ? `<div class="confirm-reason">${esc(c.info.reason)}</div>` : ''}`
    const foot = c.resolved
      ? `<div class="confirm-done ${c.resolved.approved ? 'ok' : 'no'}">${c.resolved.approved ? '已允许' : '已拒绝'}${c.resolved.by ? ' · ' + esc(c.resolved.by) : ''}</div>`
      : `<div class="confirm-btns"><button class="btn" data-act="deny" data-id="${c.info.id}">拒绝</button><button class="btn primary" data-act="approve" data-id="${c.info.id}">允许</button></div>`
    h += `<div class="confirm${c.resolved ? ' resolved' : ''}">${body}${foot}</div>`
  }
  if (state.busy && !(r && r.text) && !state.confirms.some(c => !c.resolved)) {
    h += head && !(r && r.reasoning) ? turnHead(true) : `<div class="thinking"><span></span><span></span><span></span></div>`
  }
  if (state.error) {
    h += `<div class="error-bar">${icon('alert')}<span>${esc(state.error)}</span><button class="mini" data-act="retry">重试</button></div>`
  }
  $tail.innerHTML = h
}

// ---------------- 滚动 ----------------

function isAtBottom() {
  return window.innerHeight + window.scrollY >= document.body.scrollHeight - 80
}
function scrollToBottom() {
  window.scrollTo(0, document.body.scrollHeight)
}
let lastAtBottom = true
window.addEventListener('scroll', () => {
  const b = isAtBottom()
  $toBottom.hidden = b
  if (b !== lastAtBottom) {
    lastAtBottom = b
    post({ type: 'scrolled', atBottom: b })
  }
  if (window.scrollY < 40 && state.hasMore) {
    state.hasMore = false
    post({ type: 'loadMore' })
  }
}, { passive: true })

// ---------------- 交互 ----------------

document.addEventListener('click', ev => {
  const t = ev.target as HTMLElement
  const a = t.closest<HTMLElement>('[data-link]')
  if (a) {
    ev.preventDefault()
    const url = a.dataset.link || ''
    if (/^https?:\/\//i.test(url)) post({ type: 'openLink', url })
    return
  }
  const el = t.closest<HTMLElement>('[data-act]')
  if (!el) return
  const act = el.dataset.act!
  const id = el.dataset.id || ''
  ev.preventDefault()
  switch (act) {
    case 'copy': {
      const blk = el.closest<HTMLElement>('[data-code]')
      if (blk) post({ type: 'copy', text: decodeURIComponent(blk.dataset.code || '') })
      break
    }
    case 'copymsg': {
      const m = state.messages.find(x => x.id === id)
      if (m) post({ type: 'copy', text: m.text })
      break
    }
    case 'toggle': {
      const blk = el.closest<HTMLElement>('.block')!
      const src = blk.querySelector<HTMLElement>('.src')!
      const out = blk.querySelector<HTMLElement>('.mermaid-out,.svg-out,.html-out')
      const showSrc = src.hasAttribute('hidden')
      src.toggleAttribute('hidden', !showSrc)
      out?.toggleAttribute('hidden', showSrc)
      el.textContent = showSrc ? '预览' : '源码'
      break
    }
    case 'step':
      state.expanded.has(id) ? state.expanded.delete(id) : state.expanded.add(id)
      render()
      break
    case 'group':
      state.expanded.has('g:' + id) ? state.expanded.delete('g:' + id) : state.expanded.add('g:' + id)
      render()
      break
    case 'fullres': {
      const m = state.messages.find(x => x.role === 'tool' && x.tool_call_id === id)
      const pre = el.previousElementSibling as HTMLElement
      if (m && pre) { pre.textContent = m.text; el.remove() }
      break
    }
    case 'approve':
    case 'deny':
      post({ type: 'confirm', id, approve: act === 'approve' })
      el.closest('.confirm-btns')?.querySelectorAll('button').forEach(b => ((b as HTMLButtonElement).disabled = true))
      break
    case 'openImage':
      post({ type: 'openImage', id, name: el.dataset.name || '' })
      break
    case 'download':
      post({ type: 'download', id, name: el.dataset.name || '' })
      break
    case 'retry':
      state.error = ''
      renderTail()
      post({ type: 'retry' })
      break
    case 'loadMore':
      post({ type: 'loadMore' })
      break
  }
})
$toBottom.addEventListener('click', () => window.scrollTo({ top: document.body.scrollHeight, behavior: 'smooth' }))

// ---------------- 宿主调用的接口 ----------------

function applyTheme() {
  const t = state.theme
  const r = document.documentElement
  r.dataset.theme = t.dark ? 'dark' : 'light'
  r.dataset.platform = t.platform
  r.dataset.compact = t.compact ? '1' : '0'
  r.style.setProperty('--fs', t.fontSize + 'px')
  setCompact(!!t.compact)
}

function sortMessages() {
  state.messages.sort((a, b) => (a.seq || Number.MAX_SAFE_INTEGER) - (b.seq || Number.MAX_SAFE_INTEGER) || a.created_at - b.created_at)
}

const api = {
  setTheme(t: Partial<typeof state.theme>) {
    Object.assign(state.theme, t)
    applyTheme()
    mermaidReady = null
    document.querySelectorAll<HTMLElement>('.mermaid-block').forEach(e => e.removeAttribute('data-done'))
    render()
  },
  setWorkers(map: Record<string, string>) {
    state.workers = map || {}
    render()
  },
  setMessages(list: Message[], hasMore: boolean) {
    state.messages = (list || []).slice()
    sortMessages()
    state.hasMore = !!hasMore
    state.run = null
    state.error = ''
    state.confirms = state.confirms.filter(c => !c.resolved)
    render()
    requestAnimationFrame(() => requestAnimationFrame(scrollToBottom))
  },
  prependMessages(list: Message[], hasMore: boolean) {
    const ids = new Set(state.messages.map(m => m.id))
    const h0 = document.body.scrollHeight
    state.messages = (list || []).filter(m => !ids.has(m.id)).concat(state.messages)
    sortMessages()
    state.hasMore = !!hasMore
    render()
    requestAnimationFrame(() => window.scrollTo(0, window.scrollY + document.body.scrollHeight - h0))
  },
  upsertMessage(m: Message) {
    const i = state.messages.findIndex(x => x.id === m.id)
    if (i >= 0) state.messages[i] = m
    else state.messages.push(m)
    sortMessages()
    if (m.role === 'assistant' && state.run) {
      state.run.text = ''
      state.run.reasoning = ''
    }
    if (m.role === 'tool') state.running.delete(m.tool_call_id)
    if (m.role === 'user') state.error = ''
    render()
  },
  event(e: SessionEvent) {
    switch (e.kind) {
      case 'run_started':
        state.busy = true
        state.error = ''
        state.run = { id: e.run_id, text: '', reasoning: '' }
        break
      case 'text_delta':
        if (!state.run) state.run = { id: e.run_id, text: '', reasoning: '' }
        state.run.text += e.text
        state.busy = true
        renderTailOnly()
        return
      case 'reasoning_delta':
        if (!state.run) state.run = { id: e.run_id, text: '', reasoning: '' }
        state.run.reasoning += e.text
        state.busy = true
        renderTailOnly()
        return
      case 'tool_call':
        state.running.set(e.call.id, 'running')
        break
      case 'tool_result':
        state.running.set(e.call_id, e.ok ? 'ok' : 'fail')
        break
      case 'message':
        api.upsertMessage(e.message)
        return
      case 'confirm':
        state.confirms.push({ info: e.confirm })
        break
      case 'confirm_resolved': {
        const c = state.confirms.find(x => x.info.id === e.confirm_id)
        if (c) c.resolved = { approved: e.approved, by: e.by }
        break
      }
      case 'run_finished':
        state.busy = false
        state.run = null
        state.running.clear()
        state.confirms = []
        if (e.status === 'error' && e.error) state.error = e.error
        break
    }
    render()
  },
  setImage(id: string, dataUrl: string) {
    document.querySelectorAll<HTMLImageElement>(`img[data-att="${id}"]`).forEach(i => {
      if (!i.src) i.src = dataUrl
    })
    state.images.set(id + ':t', dataUrl)
    state.images.set(id, dataUrl)
  },
  setPendingConfirm(c: ConfirmInfo | null) {
    state.confirms = c ? [{ info: c }] : []
    render()
  },
  setBusy(b: boolean) {
    state.busy = !!b
    if (!b) state.run = null
    render()
  },
  /** 回复者：默认智能体传 {name: 'Limon'}（显示柠檬宝宝）；自定义智能体传 {name, color}（显示首字母色块） */
  setAssistant(a: { name?: string; color?: string; mascot?: boolean }) {
    const name = (a && a.name) || 'Limon'
    state.assistant = { name, color: (a && a.color) || '', mascot: a && typeof a.mascot === 'boolean' ? a.mascot : !(a && a.color) }
    render()
  },
  /** 组件作答失败（docs/renderer.md）：恢复可操作并显示原因 */
  uiAnswerFailed(id: string, reason: string) {
    uiAnswerFailed(String(id || ''), String(reason || ''))
  },
  scrollToBottom,
  clear() {
    state.messages = []
    state.run = null
    state.busy = false
    state.confirms = []
    state.error = ''
    state.hasMore = false
    render()
  },
}

let tailQueued = false
function renderTailOnly() {
  if (tailQueued) return
  tailQueued = true
  frame(() => {
    tailQueued = false
    const atBottom = isAtBottom()
    renderTail()
    enhance($tail)
    if (atBottom) scrollToBottom()
  })
}

initUi({ post, renderMd, enhance })
;(window as any).limon = api
applyTheme()
post({ type: 'ready' })
