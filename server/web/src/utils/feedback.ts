// 全局提示：AppBridge 在 <a-app> 里取到带主题的 message / modal 后绑定到这里，非组件代码也能用。
import type { App } from 'antdv-next'

type AppApi = ReturnType<typeof App.useApp>

let bound: AppApi | null = null

export function bindFeedback(api: AppApi) {
  bound = api
}

export const toast = {
  success: (text: string) => bound?.message.success(text),
  error: (text: string) => bound?.message.error(text),
  warning: (text: string) => bound?.message.warning(text),
  info: (text: string) => bound?.message.info(text),
}

/** 右下角的通知卡片（网页聊天收到通知时） */
export function notify(opts: { title: string; body?: string; onClick?: () => void }) {
  bound?.notification.open({
    title: opts.title,
    description: opts.body,
    placement: 'bottomRight',
    duration: 6,
    onClick: opts.onClick,
    style: opts.onClick ? { cursor: 'pointer' } : undefined,
  })
}

export interface ConfirmOptions {
  title: string
  content?: string
  okText?: string
  danger?: boolean
}

/** 确认对话框；点确定返回 true */
export function confirm(opts: ConfirmOptions): Promise<boolean> {
  return new Promise((resolve) => {
    if (!bound) {
      resolve(window.confirm(opts.title))
      return
    }
    bound.modal.confirm({
      title: opts.title,
      content: opts.content,
      okText: opts.okText ?? '确定',
      cancelText: '取消',
      okButtonProps: opts.danger ? { danger: true } : undefined,
      onOk: () => resolve(true),
      onCancel: () => resolve(false),
    })
  })
}

export async function copyText(text: string) {
  try {
    await navigator.clipboard.writeText(text)
    toast.success('已复制')
  } catch {
    toast.error('复制失败，请手动选择复制')
  }
}
