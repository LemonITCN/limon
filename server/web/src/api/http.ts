// 请求封装：同源 /api，Cookie 登录。管理后台（/api/admin/*、/api/setup/*，Cookie limon_admin）与
// 网页聊天（其余接口，Cookie limon_web）是两套独立的登录，各有各的 CSRF 值。
// - 非 GET 请求自动带 X-Limon-CSRF（登录或取「我」时拿到，只存在内存里）
// - 出错时默认提示服务器返回的 error.message；401 / 423 / 要求改密码交给各自的监听
import { toast } from '@/utils/feedback'

export class ApiError extends Error {
  constructor(
    public status: number,
    public code: string,
    message: string,
  ) {
    super(message)
  }
}

export interface RequestOptions {
  query?: Record<string, unknown>
  body?: unknown
  /** 原样发送的请求体（文件、zip） */
  raw?: Blob
  /** 不自动弹出错误提示（调用方自己处理） */
  silent?: boolean
  /** 401 时不触发全局跳登录（登录、初始化等接口自己处理） */
  noAuthRedirect?: boolean
  /** 额外的请求头 */
  headers?: Record<string, string>
}

/** admin = 管理后台；chat = 网页聊天 */
export type Area = 'admin' | 'chat'

export function areaOf(path: string): Area {
  return path.startsWith('/admin/') || path.startsWith('/setup/') ? 'admin' : 'chat'
}

const csrfTokens: Record<Area, string> = { admin: '', chat: '' }

export function setCsrf(token: string, area: Area = 'admin') {
  csrfTokens[area] = token || ''
}

export function csrfOf(area: Area): string {
  return csrfTokens[area]
}

type AuthListener = () => void
const listeners: Record<'auth' | 'pw' | 'locked', Record<Area, AuthListener[]>> = {
  auth: { admin: [], chat: [] },
  pw: { admin: [], chat: [] },
  locked: { admin: [], chat: [] },
}

/** 接口返回 password_change_required：必须先改密码 */
export function onPasswordChangeRequired(fn: AuthListener, area: Area = 'admin') {
  listeners.pw[area].push(fn)
}

export function onUnauthorized(fn: AuthListener, area: Area = 'admin') {
  listeners.auth[area].push(fn)
}

/** 接口返回 423 locked（网页聊天的「每次进入都验证」） */
export function onLocked(fn: AuthListener, area: Area = 'chat') {
  listeners.locked[area].push(fn)
}

function buildQuery(query?: Record<string, unknown>): string {
  if (!query) return ''
  const q = new URLSearchParams()
  for (const [k, v] of Object.entries(query)) {
    if (v === undefined || v === null || v === '') continue
    q.set(k, String(v))
  }
  const s = q.toString()
  return s ? '?' + s : ''
}

export async function request<T>(method: string, path: string, opts: RequestOptions = {}): Promise<T> {
  const hasBody = opts.body !== undefined
  const area = areaOf(path)
  const headers: Record<string, string> = { Accept: 'application/json', ...(opts.headers ?? {}) }
  if (method !== 'GET') headers['X-Limon-CSRF'] = csrfTokens[area]
  if (hasBody) headers['Content-Type'] = 'application/json'
  if (opts.raw) headers['Content-Type'] = 'application/octet-stream'

  let res: Response
  try {
    res = await fetch('/api' + path + buildQuery(opts.query), {
      method,
      credentials: 'same-origin',
      headers,
      body: opts.raw ?? (hasBody ? JSON.stringify(opts.body) : undefined),
    })
  } catch {
    const err = new ApiError(0, 'network', '连不上服务器，请检查网络')
    if (!opts.silent) toast.error(err.message)
    throw err
  }

  let body: any = null
  const text = await res.text()
  if (text) {
    try {
      body = JSON.parse(text)
    } catch {
      body = null
    }
  }
  if (!res.ok) {
    const e = body?.error ?? {}
    const err = new ApiError(res.status, e.code ?? 'http_' + res.status, e.message || `请求失败（${res.status}）`)
    if (res.status === 401 && !opts.noAuthRedirect) {
      listeners.auth[area].forEach((l) => l())
    } else if (err.code === 'password_change_required') {
      listeners.pw[area].forEach((l) => l())
    } else if (err.code === 'locked' && !opts.noAuthRedirect) {
      listeners.locked[area].forEach((l) => l())
    } else if (!opts.silent) {
      toast.error(err.message)
    }
    throw err
  }
  return body as T
}

export const get = <T>(path: string, query?: Record<string, unknown>, opts: RequestOptions = {}) =>
  request<T>('GET', path, { ...opts, query })
export const post = <T>(path: string, body: unknown = {}, opts: RequestOptions = {}) => request<T>('POST', path, { ...opts, body })
export const put = <T>(path: string, body: unknown, opts: RequestOptions = {}) => request<T>('PUT', path, { ...opts, body })
export const del = <T>(path: string, opts: RequestOptions = {}) => request<T>('DELETE', path, opts)

export function errorText(e: unknown): string {
  if (e instanceof Error) return e.message
  return String(e)
}
