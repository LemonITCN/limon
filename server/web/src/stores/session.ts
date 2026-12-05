// 当前登录的管理员（CSRF 令牌只放内存，刷新页面后用 GET /api/admin/me 取回）。
import { reactive } from 'vue'
import { me, setCsrf, type PublicUser } from '@/api'

export const session = reactive({
  user: null as PublicUser | null,
  checked: false,
  /** 管理员被重置过密码：必须先改密码才能用后台 */
  mustChange: false,
})

export function setSession(user: PublicUser, csrf: string, mustChange = false) {
  session.user = user
  session.checked = true
  session.mustChange = mustChange
  setCsrf(csrf)
}

export function clearSession() {
  session.user = null
  session.checked = true
  session.mustChange = false
  setCsrf('')
}

/** 取回登录状态；没登录返回 false */
export async function restoreSession(): Promise<boolean> {
  if (session.user) return true
  try {
    const r = await me()
    setSession(r.user, r.csrf, !!r.must_change_password)
    return true
  } catch {
    clearSession()
    return false
  }
}
