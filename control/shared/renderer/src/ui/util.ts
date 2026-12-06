// 组件共用的小工具。Markdown、通信等由 main.ts 在 initUi 时注入，避免循环依赖。

export interface Deps {
  post: (obj: unknown) => void
  renderMd: (text: string) => string
  enhance: (root: HTMLElement) => void
}

export const deps: Deps = {
  post: () => {},
  renderMd: t => esc(t),
  enhance: () => {},
}

export function esc(s: any): string {
  return String(s ?? '').replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]!))
}

export function md(text: string | undefined): string {
  return text ? `<div class="md">${deps.renderMd(String(text))}</div>` : ''
}

/** docs/platform.md 1.1 的颜色表。 */
export const COLORS: Record<string, string> = {
  lemon: '#E0C200', green: '#3DB83A', teal: '#14A3A3', blue: '#2A62D6', indigo: '#5B5BD6',
  purple: '#9B51E0', pink: '#E5488A', red: '#E5484D', orange: '#F08C00', gray: '#6B7280',
}

/** 图表与多组数据默认的配色顺序 */
export const PALETTE = ['blue', 'teal', 'orange', 'purple', 'pink', 'green', 'indigo', 'red', 'lemon', 'gray']

export function color(name: string | undefined, fallback = 'lemon'): string {
  return COLORS[name || ''] || COLORS[fallback] || COLORS.lemon
}

export function isUrl(u: any): u is string {
  return typeof u === 'string' && /^https?:\/\//i.test(u)
}

export function arr<T>(v: T[] | undefined | null): T[] {
  return Array.isArray(v) ? v : []
}

export function num(v: any): number | null {
  if (typeof v === 'number' && isFinite(v)) return v
  if (typeof v === 'string' && v.trim() !== '' && isFinite(+v)) return +v
  return null
}

/** 数字显示：千分位，最多两位小数。 */
export function fmtNum(v: number): string {
  if (!isFinite(v)) return ''
  const abs = Math.abs(v)
  const digits = abs >= 1000 ? 0 : abs >= 1 ? 2 : 4
  return v.toLocaleString('zh-CN', { maximumFractionDigits: digits })
}

/** 提交按钮（提交中显示转圈）。 */
export function submitBtn(label: string, opts: { pending: boolean; disabled?: boolean; danger?: boolean; primary?: boolean; ua?: string; extra?: string }) {
  const cls = `btn ${opts.danger ? 'danger' : opts.primary === false ? '' : 'primary'}`
  return `<button class="${cls}" data-ua="${opts.ua || 'submit'}"${opts.extra || ''}${opts.disabled || opts.pending ? ' disabled' : ''}>${opts.pending ? '<span class="spin"></span>' : ''}${esc(label)}</button>`
}
