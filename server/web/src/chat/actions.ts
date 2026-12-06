// 会话的置顶、重命名、删除（会话列表与会话页共用）。
import * as api from './api'
import { removeSession, upsertSession } from './store'
import { ui } from './ui'
import { confirm, toast } from '@/utils/feedback'

export async function togglePin(s: api.Session) {
  try {
    upsertSession(await api.patchSession(s.id, { pinned: !s.pinned }))
  } catch {
    /* 已统一提示 */
  }
}

export function askRename(s: api.Session) {
  ui.rename = { open: true, id: s.id, title: s.title }
}

export async function doRename(id: string, title: string) {
  upsertSession(await api.patchSession(id, { title: title.trim() }))
}

export async function askDelete(s: api.Session): Promise<boolean> {
  const ok = await confirm({ title: `删除会话「${s.title || '新会话'}」？`, content: '消息与附件会一起删除，不能恢复。', okText: '删除', danger: true })
  if (!ok) return false
  try {
    await api.deleteSession(s.id)
    removeSession(s.id)
    toast.success('已删除')
    return true
  } catch {
    return false
  }
}
