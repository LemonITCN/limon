// 会话页的状态与动作（对照原生客户端的 SessionModel）：消息交给渲染器，外围的模型、worker、档位、MCP、记忆、附件、引用由这里管。
import { computed, reactive } from 'vue'
import { errorText } from '@/api'
import { copyText, toast } from '@/utils/feedback'
import * as api from './api'
import { agentOf, chat, chatPrefs, modelInfo, savePrefs, subscribe, unsubscribe, upsertSession } from './store'
import { RendererBridge, type RendererMsg } from './renderer'
import { ui } from './ui'

export interface PendingFile {
  key: number
  file: File
  name: string
  size: number
  mime: string
  progress: number
  state: 'uploading' | 'done' | 'failed'
  error: string
  att: api.Attachment | null
  preview: string
  abort: AbortController
}

export interface McpGroup {
  key: string
  title: string
  items: api.SessionMcp[]
}

const PAGE = 200
let seqKey = 0

export function createSessionCtl() {
  const bridge = new RendererBridge()
  let all: api.Message[] = []
  let hasMore = false
  let loading = false
  let loadingMore = false
  let lastUser: { text: string; ids: string[] } | null = null
  const imageCache = new Map<string, string>()
  const imageWait = new Map<string, Promise<string | null>>()

  const s = reactive({
    session: null as api.Session | null,
    agentId: null as string | null,
    model: null as api.ModelRef | null,
    permission: 'full' as api.Permission,
    workers: [] as string[],
    disabledMcp: [] as string[],
    useMemory: true,
    contributeMemory: true,
    /** 联网搜索（新会话默认打开） */
    webSearch: true,
    /** 思考等级（空 = 模型默认） */
    reasoningEffort: '',
    busy: false,
    queued: 0,
    sending: false,
    /** 还没有消息（显示空白页） */
    empty: true,
    loaded: false,
    text: '',
    files: [] as PendingFile[],
    refs: [] as api.FileRef[],
    deliverOn: false,
    deliverWorker: '' as string,
    mcpGroups: [] as McpGroup[],
    mcpLoading: false,
  })

  const agent = computed(() => agentOf(s.agentId))
  const isDefaultAgent = computed(() => !s.agentId)
  const computerAllowed = computed(() => agent.value?.capabilities.computer ?? true)
  const incognito = computed(() => !s.useMemory && !s.contributeMemory)
  const title = computed(() => (s.session ? s.session.title || '新会话' : '新会话'))
  const uploading = computed(() => s.files.some((f) => f.state === 'uploading'))
  const canSend = computed(() => {
    const hasText = s.text.trim().length > 0
    const hasAtt = s.files.some((f) => f.state === 'done')
    return (hasText || hasAtt || s.refs.length > 0) && !uploading.value && !s.sending
  })
  const enabledMcpCount = computed(() => s.mcpGroups.flatMap((g) => g.items).filter((m) => m.enabled && !s.disabledMcp.includes(m.id)).length)
  /** 「同时存到」可选的电脑（会话引用的） */
  const deliverTargets = computed(() => s.workers.filter((w) => chat.workers.some((x) => x.id === w)))

  // ---------------- 渲染器 ----------------

  function theme() {
    bridge.call('setTheme', { dark: document.documentElement.dataset.theme === 'dark', platform: 'web', fontSize: ui.compact ? 15 : 15, compact: ui.compact })
  }

  function pushWorkers() {
    const map: Record<string, string> = {}
    for (const w of chat.workers) map[w.id] = w.name
    bridge.call('setWorkers', map)
  }

  let lastAssistant = ''
  function pushAssistant(force = false) {
    let payload: Record<string, unknown>
    if (!s.agentId) payload = { name: 'Limon' }
    else if (agent.value) payload = { name: agent.value.name || '智能体', color: agent.value.color, mascot: false }
    else if (chat.agents.length) payload = { name: 'Limon' } // 智能体已删除：按默认智能体处理
    else return
    const j = JSON.stringify(payload)
    if (!force && j === lastAssistant) return
    lastAssistant = j
    bridge.call('setAssistant', payload)
  }

  bridge.onReady = () => {
    theme()
    pushWorkers()
    pushAssistant(true)
    if (!s.session) bridge.call('clear')
    else if (s.loaded) {
      bridge.call('setMessages', all, hasMore)
      bridge.call('setBusy', s.busy)
      bridge.call('setPendingConfirm', s.session.pending_confirm ?? null)
    }
  }

  bridge.onMessage_ = (m: RendererMsg) => {
    switch (m.type) {
      case 'needImage':
        loadImage(String(m.id), !!m.thumb)
        break
      case 'needMedia':
        loadMedia(String(m.id))
        break
      case 'saveImage': {
        // 查看器里保存网页生成的图片（SVG、流程图转成的 PNG）
        const bin = atob(String(m.data ?? ''))
        const buf = new Uint8Array(bin.length)
        for (let i = 0; i < bin.length; i++) buf[i] = bin.charCodeAt(i)
        const url = URL.createObjectURL(new Blob([buf], { type: String(m.mime || 'image/png') }))
        const a = document.createElement('a')
        a.href = url
        a.download = String(m.name || '图片.png')
        document.body.appendChild(a)
        a.click()
        a.remove()
        setTimeout(() => URL.revokeObjectURL(url), 10000)
        break
      }
      case 'confirm':
        if (s.session) api.confirm(s.session.id, String(m.id), !!m.approve, typeof m.choice === 'string' && m.choice ? m.choice : undefined).catch(() => undefined)
        break
      case 'secret':
        // answer 含密码：原样提交，不打印、不落盘
        if (s.session && m.answer && typeof m.answer === 'object') api.secret(s.session.id, m.answer as Record<string, unknown>).catch(() => undefined)
        break
      case 'uiAnswer':
        answerUi(String(m.id ?? ''), m.value)
        break
      case 'retry':
        retry()
        break
      case 'openSession':
        if (typeof m.id === 'string' && m.id) onOpen(m.id)
        break
      case 'loadMore':
        loadMore()
        break
      case 'copy':
        copyText(String(m.text ?? ''))
        break
      case 'openLink': {
        const u = String(m.url ?? '')
        if (/^https?:\/\//i.test(u)) window.open(u, '_blank', 'noopener,noreferrer')
        break
      }
      case 'download': {
        const a = document.createElement('a')
        a.href = api.attachmentUrl(String(m.id))
        a.download = String(m.name || '文件')
        document.body.appendChild(a)
        a.click()
        a.remove()
        break
      }
    }
  }

  /** 交互组件作答：成功后服务器推送组件更新与用户消息（照常 upsertMessage）；失败时让组件恢复可操作并显示原因 */
  async function answerUi(uiId: string, value: unknown) {
    const sid = s.session?.id
    if (!sid || !uiId) {
      bridge.call('uiAnswerFailed', uiId, '会话还没有加载好，请稍后再试')
      return
    }
    try {
      const m = await api.answerUi(sid, uiId, value)
      if (m && m.id && s.session?.id === sid) {
        upsertLocal(m)
        bridge.call('upsertMessage', m)
        if (m.queued) s.queued++
      }
    } catch (e) {
      bridge.call('uiAnswerFailed', uiId, errorText(e))
    }
  }

  /** 查看器要播放的视频（docs/renderer.md needMedia）：整个下载后分块送给渲染器，不缓存 */
  async function loadMedia(id: string) {
    try {
      const r = await fetch(api.attachmentUrl(id), { credentials: 'same-origin' })
      if (!r.ok) throw new Error(r.status === 404 ? '视频已被删除' : `下载失败（${r.status}）`)
      const data = new Uint8Array(await r.arrayBuffer())
      const CHUNK = 1 << 20
      for (let off = 0; off < data.length; off += CHUNK) {
        const part = data.subarray(off, off + CHUNK)
        let bin = ''
        for (let i = 0; i < part.length; i += 0x8000) bin += String.fromCharCode(...part.subarray(i, i + 0x8000))
        bridge.call('mediaChunk', id, btoa(bin), off + CHUNK >= data.length)
      }
      if (!data.length) bridge.call('mediaChunk', id, '', true)
    } catch (e) {
      bridge.call('mediaFailed', id, e instanceof Error && e.message ? e.message : '视频加载失败')
    }
  }

  async function loadImage(id: string, thumb: boolean) {
    const key = id + (thumb ? ':t' : '')
    const have = imageCache.get(key)
    if (have) {
      bridge.call('setImage', id, have)
      return
    }
    let p = imageWait.get(key)
    if (!p) {
      p = (async () => {
        try {
          const r = await fetch(api.attachmentUrl(id, thumb), { credentials: 'same-origin' })
          if (!r.ok) return null
          const blob = await r.blob()
          return await new Promise<string>((res, rej) => {
            const fr = new FileReader()
            fr.onload = () => res(String(fr.result))
            fr.onerror = () => rej(fr.error)
            fr.readAsDataURL(blob)
          })
        } catch {
          return null
        }
      })()
      imageWait.set(key, p)
    }
    const url = await p
    imageWait.delete(key)
    if (!url) return
    if (imageCache.size > 300) imageCache.clear()
    imageCache.set(key, url)
    bridge.call('setImage', id, url)
  }

  // ---------------- 打开会话 ----------------

  function apply(x: api.Session) {
    s.workers = [...x.workers]
    s.model = x.model
    s.permission = x.permission
    s.disabledMcp = [...x.disabled_mcp]
    s.busy = x.status === 'running' || x.status === 'waiting_confirm'
    s.agentId = x.agent_id
    s.useMemory = x.use_memory
    s.contributeMemory = x.contribute_memory
    s.webSearch = x.web_search !== false
    s.reasoningEffort = x.reasoning_effort ?? ''
    pushAssistant()
  }

  function resetComposer() {
    s.files.forEach((f) => f.state === 'uploading' && f.abort.abort())
    s.files = []
    s.refs = []
    s.text = ''
    s.deliverOn = false
  }

  /** 进入新会话（agentId 为空 = 默认智能体） */
  function openNew(agentId: string | null = null) {
    if (s.session) unsubscribe(s.session.id)
    s.session = null
    s.loaded = false
    s.empty = true
    s.busy = false
    s.queued = 0
    all = []
    hasMore = false
    lastUser = null
    s.disabledMcp = []
    s.useMemory = true
    s.contributeMemory = true
    s.webSearch = true
    s.reasoningEffort = ''
    resetComposer()
    selectAgent(agentId ? (agentOf(agentId) ?? null) : null)
    bridge.call('clear')
  }

  async function openSession(id: string) {
    if (s.session?.id === id) return
    if (s.session) unsubscribe(s.session.id)
    resetComposer()
    s.queued = 0
    s.loaded = false
    s.empty = false
    all = []
    hasMore = false
    lastUser = null
    const cached = chat.sessions.find((x) => x.id === id)
    s.session = cached ?? null
    if (cached) apply(cached)
    bridge.call('setMessages', [], false)
    subscribe(id)
    if (!cached) {
      try {
        const x = await api.getSession(id)
        s.session = x
        apply(x)
      } catch {
        return
      }
    }
    await reload()
    loadMcp()
  }

  /** 重新取最近一页消息（打开会话、事件流重连后） */
  async function reload() {
    const sid = s.session?.id
    if (!sid || loading) return
    loading = true
    try {
      const list = await api.messagesBefore(sid, Number.MAX_SAFE_INTEGER, PAGE)
      if (s.session?.id !== sid) return
      all = list
      hasMore = list.length >= PAGE
      s.loaded = true
      s.empty = list.length === 0
      scanLastUser()
      bridge.call('setMessages', all, hasMore)
      try {
        const x = await api.getSession(sid)
        if (s.session?.id !== sid) return
        s.session = x
        apply(x)
        upsertSession(x)
      } catch {
        /* 忽略 */
      }
      bridge.call('setBusy', s.busy)
      bridge.call('setPendingConfirm', s.session?.pending_confirm ?? null)
    } catch {
      /* 已统一提示 */
    } finally {
      loading = false
    }
  }

  async function loadMore() {
    const sid = s.session?.id
    if (!sid || !hasMore || loadingMore) return
    loadingMore = true
    try {
      const first = all.length ? all[0].seq : Number.MAX_SAFE_INTEGER
      const chunk = await api.messagesBefore(sid, first, PAGE)
      if (s.session?.id !== sid) return
      hasMore = chunk.length >= PAGE
      all = chunk.concat(all)
      bridge.call('prependMessages', chunk, hasMore)
    } catch {
      /* 已统一提示 */
    } finally {
      loadingMore = false
    }
  }

  function scanLastUser() {
    for (let i = all.length - 1; i >= 0; i--) {
      if (all[i].role === 'user') {
        lastUser = { text: all[i].text, ids: (all[i].attachments ?? []).map((a) => a.id) }
        return
      }
    }
  }

  function upsertLocal(m: api.Message) {
    const i = all.findIndex((x) => x.id === m.id)
    if (i >= 0) all[i] = m
    else all.push(m)
    if (m.role === 'user') lastUser = { text: m.text, ids: (m.attachments ?? []).map((a) => a.id) }
  }

  // ---------------- 事件 ----------------

  function handleEvent(sid: string, e: api.SessionEvent) {
    if (sid !== s.session?.id) return
    switch (e.kind) {
      case 'message': {
        const m = e.message as api.Message
        upsertLocal(m)
        bridge.call('upsertMessage', m)
        s.empty = false
        break
      }
      case 'run_started':
        runEventSeen = true
        s.busy = true
        if (s.queued > 0) s.queued--
        bridge.call('event', e)
        break
      case 'run_finished':
        runEventSeen = true
        s.busy = false
        if (e.status === 'cancelled') {
          // 停止时服务器清掉了插话与排队
          all = all.filter((m) => !m.queued)
          s.queued = 0
        }
        bridge.call('event', e)
        bridge.call('setBusy', false)
        break
      default:
        bridge.call('event', e)
    }
  }

  function sessionChanged(x: api.Session) {
    if (x.id !== s.session?.id) return
    const was = s.busy
    s.session = x
    apply(x)
    if (was !== s.busy) bridge.call('setBusy', s.busy)
  }

  // ---------------- 发送 ----------------

  function firstChatModel(): api.ModelRef | null {
    const m = chat.models.find((x) => x.kind !== 'image') ?? chat.models[0]
    return m ? { provider_id: m.provider_id, model_id: m.model_id } : null
  }

  /** 发送。AI 正在工作时默认插话（这一轮下一步就读到），queue 为 true 时排队到这一轮结束后再发 */
  async function send(queue = false): Promise<boolean> {
    if (!canSend.value) return false
    const text = s.text
    const ids = s.files.filter((f) => f.state === 'done' && f.att).map((f) => f.att!.id)
    const refs = [...s.refs]
    const deliver = ids.length && s.deliverOn && s.deliverWorker && s.workers.includes(s.deliverWorker) ? s.deliverWorker : undefined
    const files = s.files
    s.text = ''
    s.files = []
    s.refs = []
    const ok = await sendRaw(text, ids, refs, deliver, s.busy ? (queue ? 'queue' : 'steer') : undefined)
    if (!ok && !s.text) {
      s.text = text
      s.files = files
      s.refs = refs
    }
    return ok
  }

  function retry() {
    if (lastUser) sendRaw(lastUser.text, lastUser.ids)
  }

  /** 发送后有没有收到过这个会话的 run_started / run_finished */
  let runEventSeen = false

  /** 新会话第一条消息时先建会话，返回新会话 id（交给页面换地址） */
  let onCreated: (id: string) => void = () => {}
  /** 渲染器里点了「查看这次执行」等：打开另一个会话 */
  let onOpen: (id: string) => void = () => {}

  async function sendRaw(text: string, ids: string[], refs: api.FileRef[] = [], deliver?: string, mode?: 'steer' | 'queue'): Promise<boolean> {
    s.sending = true
    try {
      if (!s.session) {
        const usable = s.model && (!chat.models.length || modelInfo(s.model)) ? s.model : null
        const model = usable ?? firstChatModel()
        if (!model) {
          toast.error('没有可用的模型，请联系管理员')
          return false
        }
        s.model = model
        const body: api.NewSession = { model, permission: s.permission, workers: computerAllowed.value ? s.workers : [], use_memory: s.useMemory, contribute_memory: s.contributeMemory, web_search: s.webSearch }
        if (s.disabledMcp.length) body.disabled_mcp = s.disabledMcp
        if (s.agentId) body.agent_id = s.agentId
        if (s.reasoningEffort && modelInfo(model)?.efforts?.includes(s.reasoningEffort)) body.reasoning_effort = s.reasoningEffort
        const x = await api.createSession(body)
        s.session = x
        apply(x)
        s.loaded = true
        all = []
        hasMore = false
        upsertSession(x)
        subscribe(x.id)
        onCreated(x.id)
      }
      const sid = s.session.id
      runEventSeen = false
      const b: { text: string; attachments: string[]; refs?: api.FileRef[]; deliver_worker?: string; mode?: 'steer' | 'queue' } = { text, attachments: ids }
      if (mode) b.mode = mode
      if (refs.length) b.refs = refs
      if (deliver) b.deliver_worker = deliver
      const m = await api.sendMessage(sid, b)
      upsertLocal(m)
      bridge.call('upsertMessage', m)
      s.empty = false
      if (m.queued) {
        if (!m.steer) s.queued++
      } else if (!s.busy && !runEventSeen) {
        // 模型回得快时，这一轮的开始与结束事件可能比发送接口的响应先到：那时已经是最终状态，不能再标成运行中
        s.busy = true
        bridge.call('setBusy', true)
      }
      chatPrefs.lastModel = s.model
      chatPrefs.lastWorkers = [...s.workers]
      chatPrefs.lastPermission = s.permission
      savePrefs()
      return true
    } catch {
      // 出错提示已由 http.ts 统一弹出
      return false
    } finally {
      s.sending = false
    }
  }

  async function stop() {
    if (!s.session) return
    try {
      await api.cancel(s.session.id)
      s.queued = 0
    } catch {
      /* 已统一提示 */
    }
  }

  // ---------------- 附件 ----------------

  function addFiles(list: FileList | File[]) {
    const limit = (chat.me?.max_upload_mb || 100) * 1024 * 1024
    for (const file of Array.from(list)) {
      if (file.size > limit) {
        toast.error(`「${file.name}」超过单个文件上限 ${chat.me?.max_upload_mb || 100} MB`)
        continue
      }
      const pf = reactive<PendingFile>({
        key: ++seqKey,
        file,
        name: file.name || '文件',
        size: file.size,
        mime: file.type || 'application/octet-stream',
        progress: 0,
        state: 'uploading',
        error: '',
        att: null,
        preview: file.type.startsWith('image/') && file.size < 20 << 20 ? URL.createObjectURL(file) : '',
        abort: new AbortController(),
      }) as PendingFile
      s.files.push(pf)
      api
        .uploadAttachment(file, (p) => (pf.progress = p), pf.abort.signal)
        .then((a) => {
          pf.att = a
          pf.state = 'done'
          pf.progress = 1
        })
        .catch((e) => {
          pf.state = 'failed'
          pf.error = errorText(e)
          if ((e as { code?: string }).code !== 'aborted') toast.error(`「${pf.name}」${pf.error}`)
        })
    }
    if (!s.deliverWorker && deliverTargets.value.length) s.deliverWorker = deliverTargets.value[0]
  }

  function removeFile(f: PendingFile) {
    if (f.state === 'uploading') f.abort.abort()
    if (f.preview) URL.revokeObjectURL(f.preview)
    s.files = s.files.filter((x) => x.key !== f.key)
  }

  function addRefs(list: api.FileRef[]) {
    for (const r of list) if (!s.refs.some((x) => x.worker_id === r.worker_id && x.path === r.path)) s.refs.push(r)
    // 引用了哪台电脑的文件，那台电脑就加入会话引用（服务器也会自动加）
    const add = [...new Set(list.map((r) => r.worker_id))].filter((w) => !s.workers.includes(w))
    if (add.length) setWorkers([...s.workers, ...add])
  }

  function removeRef(r: api.FileRef) {
    s.refs = s.refs.filter((x) => !(x.worker_id === r.worker_id && x.path === r.path))
  }

  // ---------------- 会话设置（已有会话立即保存） ----------------

  async function patch(b: Parameters<typeof api.patchSession>[1]) {
    if (!s.session) return
    try {
      const x = await api.patchSession(s.session.id, b)
      upsertSession(x)
    } catch {
      if (s.session) apply(s.session)
    }
  }

  function setWorkers(ids: string[]) {
    s.workers = ids
    if (s.deliverWorker && !ids.includes(s.deliverWorker)) s.deliverWorker = ids[0] ?? ''
    if (!s.deliverWorker && ids.length) s.deliverWorker = ids[0]
    patch({ workers: ids })
    if (!s.session) {
      chatPrefs.lastWorkers = ids
      savePrefs()
    }
    loadMcp()
  }

  function toggleWorker(id: string) {
    setWorkers(s.workers.includes(id) ? s.workers.filter((w) => w !== id) : [...s.workers, id])
  }

  function setModel(m: api.ModelRef) {
    s.model = m
    // 新模型没有当前这一档就回到模型默认（已有会话由服务器清，返回后刷新）
    if (!s.session && !modelInfo(m)?.efforts?.includes(s.reasoningEffort)) s.reasoningEffort = ''
    patch({ model: m })
    chatPrefs.lastModel = m
    savePrefs()
  }

  function setPermission(p: api.Permission) {
    s.permission = p
    patch({ permission: p })
    if (!s.session) {
      chatPrefs.lastPermission = p
      savePrefs()
    }
  }

  function setUseMemory(v: boolean) {
    s.useMemory = v
    patch({ use_memory: v })
  }

  function setContributeMemory(v: boolean) {
    s.contributeMemory = v
    patch({ contribute_memory: v })
  }

  function setWebSearch(v: boolean) {
    s.webSearch = v
    patch({ web_search: v })
  }

  function setReasoningEffort(v: string) {
    s.reasoningEffort = v
    patch({ reasoning_effort: v })
  }

  function setIncognito(v: boolean) {
    s.useMemory = !v
    s.contributeMemory = !v
  }

  function setMcp(id: string, on: boolean) {
    const d = new Set(s.disabledMcp)
    if (on) d.delete(id)
    else d.add(id)
    s.disabledMcp = [...d]
    patch({ disabled_mcp: s.disabledMcp })
  }

  /** 新会话选智能体：套用它的默认值（没设的沿用上次） */
  function selectAgent(a: api.AgentDef | null) {
    if (s.session) return
    s.agentId = a?.id ?? null
    pushAssistant()
    const p = chatPrefs
    const lastWorkers = p.lastWorkers.filter((id) => !chat.workers.length || chat.workers.some((w) => w.id === id))
    s.model = (a?.model ?? p.lastModel) || null
    s.permission = a?.permission ?? p.lastPermission
    s.workers = a ? (a.capabilities.computer ? (a.workers.length ? [...a.workers] : lastWorkers) : []) : lastWorkers
    s.useMemory = true
    s.contributeMemory = true
    if (a && !a.capabilities.memory) {
      s.useMemory = false
      s.contributeMemory = false
    }
    s.deliverWorker = s.workers[0] ?? ''
    loadMcp()
  }

  async function loadMcp() {
    s.mcpLoading = true
    try {
      let items: api.SessionMcp[] = []
      if (s.session) {
        items = await api.sessionMcp(s.session.id)
      } else {
        const server = await api.myMcp().catch(() => [] as api.McpServer[])
        items = server.map((m) => ({ id: m.id, scope: m.scope, worker_id: null, name: m.name, enabled: m.enabled, status: m.status }))
        for (const w of s.workers) {
          const l = await api.workerMcp(w).catch(() => [] as api.McpServer[])
          items.push(...l.map((m) => ({ id: m.id, scope: 'worker', worker_id: w, name: m.name, enabled: m.enabled, status: m.status })))
        }
      }
      const groups: McpGroup[] = []
      const server = items.filter((m) => !m.worker_id)
      if (server.length) groups.push({ key: 'server', title: '服务器', items: server })
      for (const w of s.workers) groups.push({ key: w, title: chat.workers.find((x) => x.id === w)?.name ?? 'Worker', items: items.filter((m) => m.worker_id === w) })
      s.mcpGroups = groups
    } catch {
      /* 已统一提示 */
    } finally {
      s.mcpLoading = false
    }
  }

  return {
    s,
    bridge,
    agent,
    isDefaultAgent,
    computerAllowed,
    incognito,
    title,
    canSend,
    uploading,
    enabledMcpCount,
    deliverTargets,
    theme,
    pushWorkers,
    pushAssistant,
    openNew,
    openSession,
    reload,
    handleEvent,
    sessionChanged,
    send,
    stop,
    retry,
    addFiles,
    removeFile,
    addRefs,
    removeRef,
    setWorkers,
    toggleWorker,
    setModel,
    setReasoningEffort,
    setPermission,
    setUseMemory,
    setWebSearch,
    setContributeMemory,
    setIncognito,
    setMcp,
    selectAgent,
    loadMcp,
    set onOpen(fn: (id: string) => void) {
      onOpen = fn
    },
    set onCreated(fn: (id: string) => void) {
      onCreated = fn
    },
  }
}

export type SessionCtl = ReturnType<typeof createSessionCtl>
