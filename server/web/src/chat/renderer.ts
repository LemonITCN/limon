// 与对话渲染器（同源 iframe /renderer.html，docs/renderer.md）的桥接。
// 渲染器 → 宿主：window.parent.postMessage({limonRenderer: JSON 字符串}, 本站源)，这里核对 origin 与 source；
// 宿主 → 渲染器：iframe.contentWindow.limon.<方法>()。渲染器就绪（ready）前的调用丢弃，由 onReady 重新推送全部状态。

export type RendererMsg = { type: string; [k: string]: unknown }

export class RendererBridge {
  private frame: HTMLIFrameElement | null = null
  private ready = false
  private readonly listener = (ev: MessageEvent) => this.onMessage(ev)
  onReady: () => void = () => {}
  onMessage_: (m: RendererMsg) => void = () => {}

  attach(frame: HTMLIFrameElement) {
    this.frame = frame
    this.ready = false
    window.addEventListener('message', this.listener)
  }

  detach() {
    window.removeEventListener('message', this.listener)
    this.frame = null
    this.ready = false
  }

  get isReady() {
    return this.ready
  }

  call(method: string, ...args: unknown[]) {
    if (!this.ready || !this.frame) return
    const w = this.frame.contentWindow as (Window & { limon?: Record<string, (...a: unknown[]) => void> }) | null
    const fn = w?.limon?.[method]
    if (typeof fn !== 'function') return
    try {
      // 参数先序列化，再用渲染器页面自己的 JSON 解析：不把 Vue 的响应式代理或本页的对象交给另一个页面
      const J = (w as unknown as { JSON: JSON }).JSON
      fn(...args.map((a) => (a === undefined ? undefined : J.parse(JSON.stringify(a)))))
    } catch (e) {
      console.warn('渲染器调用失败', method, e)
    }
  }

  private onMessage(ev: MessageEvent) {
    if (!this.frame || ev.origin !== location.origin || ev.source !== this.frame.contentWindow) return
    const raw = (ev.data as { limonRenderer?: unknown } | null)?.limonRenderer
    if (typeof raw !== 'string') return
    let m: RendererMsg
    try {
      m = JSON.parse(raw)
    } catch {
      return
    }
    if (m.type === 'ready') {
      this.ready = true
      this.onReady()
      return
    }
    this.onMessage_(m)
  }
}
