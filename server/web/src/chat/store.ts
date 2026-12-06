// 网页聊天的全局状态：登录、worker、模型、智能体、会话列表、未读数与事件流（WebSocket）。
import { computed, reactive } from 'vue'
import { setCsrf } from '@/api/http'
import * as api from './api'

// ---------------- 本机偏好（只存浏览器） ----------------

const PREF_KEY = 'limon-web-prefs'

interface ChatPrefs {
  lastModel: api.ModelRef | null
  lastWorkers: string[]
  lastPermission: api.Permission
  /** enter：Enter 发送；mod：⌘/Ctrl+Enter 发送 */
  sendKey: 'enter' | 'mod'
  /** 浏览器系统通知 */
  systemNotify: boolean
}

function loadPrefs(): ChatPrefs {
  const d: ChatPrefs = { lastModel: null, lastWorkers: [], lastPermission: 'full', sendKey: 'enter', systemNotify: false }
  try {
    const v = JSON.parse(localStorage.getItem(PREF_KEY) || '{}')
    return { ...d, ...v }
  } catch {
    return d
  }
}

export const chatPrefs = reactive<ChatPrefs>(loadPrefs())

export function savePrefs() {
  try {
    localStorage.setItem(PREF_KEY, JSON.stringify(chatPrefs))
  } catch {
    /* 隐私模式 */
  }
}

// ---------------- 状态 ----------------

export const chat = reactive({
  me: null as api.Me | null,
  /** 已确认登录状态（取过一次 /api/me） */
  checked: false,
  locked: false,
  workers: [] as api.WorkerInfo[],
  models: [] as api.ModelInfo[],
  agents: [] as api.AgentDef[],
  skills: [] as api.Skill[],
  sessions: [] as api.Session[],
  sessionsMore: false,
  sessionsLoading: false,
  unread: 0,
  serverVersion: '',
  wsOnline: false,
})

export const isAuthed = computed(() => !!chat.me && !chat.me.must_change_password)

export function workerName(id: string | null | undefined): string {
  if (!id) return ''
  return chat.workers.find((w) => w.id === id)?.name ?? 'Worker'
}

export function modelInfo(m: api.ModelRef | null | undefined): api.ModelInfo | undefined {
  if (!m) return undefined
  return chat.models.find((x) => x.provider_id === m.provider_id && x.model_id === m.model_id)
}

export function agentOf(id: string | null | undefined): api.AgentDef | undefined {
  if (!id) return undefined
  return chat.agents.find((a) => a.id === id)
}

// ---------------- 登录状态 ----------------

export function setMe(me: api.Me) {
  chat.me = me
  chat.locked = me.locked
  chat.checked = true
  if (me.csrf) setCsrf(me.csrf, 'chat')
}

/** 取回登录状态；没登录返回 false */
export async function restore(): Promise<boolean> {
  if (chat.me) return true
  try {
    setMe(await api.me())
    return true
  } catch {
    chat.checked = true
    return false
  }
}

export function resetChat() {
  disconnect()
  chat.me = null
  chat.locked = false
  chat.workers = []
  chat.models = []
  chat.agents = []
  chat.skills = []
  chat.sessions = []
  chat.sessionsMore = false
  chat.unread = 0
  setCsrf('', 'chat')
}

export async function refreshMe() {
  try {
    setMe(await api.me())
  } catch {
    /* 已统一处理 */
  }
}

// ---------------- 基础数据 ----------------

export async function loadBasics() {
  const tasks: Promise<unknown>[] = [
    api.workers().then((v) => (chat.workers = v)),
    api.models().then((v) => (chat.models = v)),
    api.agents().then((v) => (chat.agents = v)),
    api.skills().then((v) => (chat.skills = v)),
    api.notifications().then((v) => (chat.unread = v.unread)),
    api.serverInfo().then((v) => (chat.serverVersion = v.version)),
    loadSessions(true),
  ]
  await Promise.allSettled(tasks)
}

export const reloadAgents = () => api.agents().then((v) => (chat.agents = v)).catch(() => undefined)
export const reloadSkills = () => api.skills().then((v) => (chat.skills = v)).catch(() => undefined)

function sortSessions() {
  chat.sessions.sort((a, b) => Number(b.pinned) - Number(a.pinned) || b.updated_at - a.updated_at)
}

export async function loadSessions(reset = false) {
  if (chat.sessionsLoading) return
  chat.sessionsLoading = true
  try {
    const unpinned = chat.sessions.filter((s) => !s.pinned)
    const before = reset || !unpinned.length ? undefined : unpinned[unpinned.length - 1].updated_at
    const list = await api.sessions(before, 50)
    if (reset) chat.sessions = list
    else {
      const have = new Set(chat.sessions.map((s) => s.id))
      chat.sessions.push(...list.filter((s) => !have.has(s.id)))
    }
    chat.sessionsMore = list.length >= 50
    sortSessions()
  } catch {
    /* 已统一提示 */
  } finally {
    chat.sessionsLoading = false
  }
}

export function upsertSession(s: api.Session) {
  const i = chat.sessions.findIndex((x) => x.id === s.id)
  if (i >= 0) chat.sessions[i] = s
  else chat.sessions.unshift(s)
  sortSessions()
  sessionListeners.forEach((l) => l(s))
}

export function removeSession(id: string) {
  chat.sessions = chat.sessions.filter((s) => s.id !== id)
  deletedListeners.forEach((l) => l(id))
}

// ---------------- 事件流 ----------------

type EventListener = (sessionId: string, e: api.SessionEvent) => void
const eventListeners = new Set<EventListener>()
const sessionListeners = new Set<(s: api.Session) => void>()
const deletedListeners = new Set<(id: string) => void>()
const reconnectListeners = new Set<() => void>()
const notifyListeners = new Set<(n: api.Notification) => void>()

export function onSessionEvent(fn: EventListener) {
  eventListeners.add(fn)
  return () => eventListeners.delete(fn)
}
export function onSessionChanged(fn: (s: api.Session) => void) {
  sessionListeners.add(fn)
  return () => sessionListeners.delete(fn)
}
export function onSessionDeleted(fn: (id: string) => void) {
  deletedListeners.add(fn)
  return () => deletedListeners.delete(fn)
}
/** 事件流断开后重新连上（期间可能漏了事件，会话页要重新取消息） */
export function onReconnect(fn: () => void) {
  reconnectListeners.add(fn)
  return () => reconnectListeners.delete(fn)
}
export function onNotification(fn: (n: api.Notification) => void) {
  notifyListeners.add(fn)
  return () => notifyListeners.delete(fn)
}

let ws: WebSocket | null = null
let wantOpen = false
let retry = 0
let retryTimer: number | undefined
let pingTimer: number | undefined
let everConnected = false
const subscribed = new Set<string>()

function send(obj: unknown) {
  if (ws && ws.readyState === WebSocket.OPEN) ws.send(JSON.stringify(obj))
}

export function subscribe(sid: string) {
  subscribed.add(sid)
  send({ type: 'subscribe', session_id: sid })
}

export function unsubscribe(sid: string) {
  subscribed.delete(sid)
  send({ type: 'unsubscribe', session_id: sid })
}

export function connect() {
  wantOpen = true
  if (ws) return
  const proto = location.protocol === 'https:' ? 'wss:' : 'ws:'
  const sock = new WebSocket(`${proto}//${location.host}/api/ws`)
  ws = sock
  sock.onopen = () => {
    retry = 0
    chat.wsOnline = true
    subscribed.forEach((sid) => send({ type: 'subscribe', session_id: sid }))
    clearInterval(pingTimer)
    pingTimer = window.setInterval(() => send({ type: 'ping' }), 30_000)
    if (everConnected) {
      reconnectListeners.forEach((l) => l())
      loadSessions(true)
      api.workers().then((v) => (chat.workers = v)).catch(() => undefined)
    }
    everConnected = true
  }
  sock.onmessage = (ev) => {
    let m: any
    try {
      m = JSON.parse(ev.data)
    } catch {
      return
    }
    switch (m.type) {
      case 'hello':
        chat.unread = m.unread ?? chat.unread
        break
      case 'event':
        eventListeners.forEach((l) => l(m.session_id, m.event))
        break
      case 'session':
        upsertSession(m.session)
        break
      case 'session_deleted':
        removeSession(m.session_id)
        break
      case 'worker': {
        const i = chat.workers.findIndex((w) => w.id === m.worker.id)
        if (i >= 0) chat.workers[i] = m.worker
        else chat.workers.push(m.worker)
        break
      }
      case 'notification':
        chat.unread += m.notification.read ? 0 : 1
        notifyListeners.forEach((l) => l(m.notification))
        break
      case 'locked':
        chat.locked = true
        break
    }
  }
  sock.onclose = () => {
    if (ws !== sock) return
    ws = null
    chat.wsOnline = false
    clearInterval(pingTimer)
    if (!wantOpen || chat.locked) return
    const delay = Math.min(30_000, 1000 * 2 ** Math.min(retry, 5))
    retry++
    clearTimeout(retryTimer)
    retryTimer = window.setTimeout(async () => {
      // 断开可能是登录失效或被锁定：先确认一下
      try {
        const me = await api.me()
        setMe(me)
        if (me.locked) return
      } catch (e) {
        if (e instanceof Error && 'status' in e && (e as { status: number }).status === 401) {
          window.dispatchEvent(new Event('limon-web-unauthorized'))
          return
        }
      }
      connect()
    }, delay)
  }
}

export function disconnect() {
  wantOpen = false
  everConnected = false
  clearTimeout(retryTimer)
  clearInterval(pingTimer)
  const s = ws
  ws = null
  chat.wsOnline = false
  s?.close()
}
