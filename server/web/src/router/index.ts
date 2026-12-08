import { createRouter, createWebHistory } from 'vue-router'
import { onLocked, onPasswordChangeRequired, onUnauthorized } from '@/api'
import { clearSession, restoreSession, session } from '@/stores/session'
import { chat, resetChat, restore as restoreChat } from '@/chat/store'

declare module 'vue-router' {
  interface RouteMeta {
    title?: string
    public?: boolean
    /** admin = 管理后台（/admin）；chat = 网页聊天（/） */
    area?: 'admin' | 'chat'
  }
}

const Empty = { render: () => null }

export const router = createRouter({
  history: createWebHistory(),
  routes: [
    // ---------- 管理后台 ----------
    { path: '/admin/setup', name: 'setup', component: () => import('@/views/SetupView.vue'), meta: { public: true, area: 'admin', title: '初始化' } },
    { path: '/admin/login', name: 'login', component: () => import('@/views/LoginView.vue'), meta: { public: true, area: 'admin', title: '登录' } },
    { path: '/admin/change-password', name: 'change-password', component: () => import('@/views/ChangePasswordView.vue'), meta: { area: 'admin', title: '修改密码' } },
    {
      path: '/admin',
      component: () => import('@/layouts/AdminLayout.vue'),
      meta: { area: 'admin' },
      children: [
        { path: '', name: 'overview', component: () => import('@/views/OverviewView.vue'), meta: { title: '概览' } },
        { path: 'users', name: 'users', component: () => import('@/views/UsersView.vue'), meta: { title: '用户' } },
        { path: 'workers', name: 'workers', component: () => import('@/views/WorkersView.vue'), meta: { title: 'Worker' } },
        { path: 'mcp', name: 'mcp', component: () => import('@/views/McpView.vue'), meta: { title: 'MCP 插件' } },
        { path: 'agents', name: 'agents', component: () => import('@/views/AgentsView.vue'), meta: { title: '智能体' } },
        { path: 'skills', name: 'skills', component: () => import('@/views/SkillsView.vue'), meta: { title: 'Skills' } },
        { path: 'providers', name: 'providers', component: () => import('@/views/ProvidersView.vue'), meta: { title: '模型供应商' } },
        { path: 'search', name: 'search', component: () => import('@/views/SearchView.vue'), meta: { title: '联网搜索' } },
        { path: 'sessions', name: 'sessions', component: () => import('@/views/SessionsView.vue'), meta: { title: '会话审计' } },
        { path: 'tasks', name: 'tasks', component: () => import('@/views/TasksView.vue'), meta: { title: '定时任务' } },
        { path: 'usage', name: 'usage', component: () => import('@/views/UsageView.vue'), meta: { title: '用量' } },
        { path: 'settings', name: 'settings', component: () => import('@/views/SettingsView.vue'), meta: { title: '设置' } },
        { path: 'audit', name: 'audit', component: () => import('@/views/AuditView.vue'), meta: { title: '审计日志' } },
        { path: 'server', name: 'server', component: () => import('@/views/ServerView.vue'), meta: { title: '服务器与账号' } },
      ],
    },
    { path: '/admin/:rest(.*)*', redirect: '/admin' },

    // ---------- 网页聊天 ----------
    { path: '/login', name: 'chat-login', component: () => import('@/chat/views/ChatLogin.vue'), meta: { public: true, area: 'chat', title: '登录' } },
    {
      path: '/',
      component: () => import('@/chat/ChatLayout.vue'),
      meta: { area: 'chat' },
      children: [
        { path: '', name: 'chat-new', component: Empty },
        { path: 'c/:id', name: 'chat-session', component: Empty },
        { path: 'workers/:id?', name: 'chat-workers', component: () => import('@/chat/views/WorkersPage.vue'), meta: { title: 'Worker' } },
        { path: 'tasks', name: 'chat-tasks', component: () => import('@/chat/views/TasksPage.vue'), meta: { title: '定时任务' } },
        { path: 'notifications', name: 'chat-notifications', component: () => import('@/chat/views/NotificationsPage.vue'), meta: { title: '通知' } },
        { path: 'settings/:section?', name: 'chat-settings', component: () => import('@/chat/views/SettingsPage.vue'), meta: { title: '设置' } },
      ],
    },
    { path: '/:rest(.*)*', redirect: '/' },
  ],
})

router.beforeEach(async (to) => {
  if (to.meta.public) return true
  if (to.meta.area === 'admin') {
    if (await restoreSession()) {
      if (session.mustChange && to.name !== 'change-password') return { name: 'change-password' }
      if (!session.mustChange && to.name === 'change-password') return '/admin'
      return true
    }
    return { name: 'login', query: to.fullPath !== '/admin' ? { next: to.fullPath } : undefined }
  }
  // 网页聊天：没登录或要先改密码都去登录页（登录页里有改密码一步）
  if ((await restoreChat()) && !chat.me?.must_change_password) return true
  return { name: 'chat-login', query: to.fullPath !== '/' ? { next: to.fullPath } : undefined }
})

function setIcon(href: string) {
  const link = document.querySelector<HTMLLinkElement>('link[rel="icon"]')
  if (link && link.getAttribute('href') !== href) link.setAttribute('href', href)
}

router.afterEach((to) => {
  if (to.meta.area === 'admin') {
    document.title = to.meta.title ? `${to.meta.title} · Limon 管理后台` : 'Limon 管理后台'
    setIcon('/favicon.svg')
  } else {
    document.title = to.meta.title ? `${to.meta.title} · Limon` : 'Limon'
    setIcon('/limon.svg')
  }
})

// ---------- 管理后台：接口返回 password_change_required / 401 ----------
onPasswordChangeRequired(() => {
  session.mustChange = true
  if (router.currentRoute.value.name !== 'change-password') router.replace({ name: 'change-password' })
}, 'admin')

onUnauthorized(() => {
  const was = !!session.user
  clearSession()
  const cur = router.currentRoute.value
  if (cur.meta.area === 'admin' && !cur.meta.public) router.replace({ name: 'login', query: was ? { expired: '1', next: cur.fullPath } : { next: cur.fullPath } })
}, 'admin')

// ---------- 网页聊天：登录失效、要改密码、被锁定 ----------
function chatExpired() {
  const was = !!chat.me
  resetChat()
  const cur = router.currentRoute.value
  if (cur.meta.area === 'chat' && !cur.meta.public) router.replace({ name: 'chat-login', query: was ? { expired: '1' } : undefined })
}
onUnauthorized(chatExpired, 'chat')
window.addEventListener('limon-web-unauthorized', chatExpired)

onPasswordChangeRequired(() => {
  if (chat.me) chat.me.must_change_password = true
  const cur = router.currentRoute.value
  if (cur.meta.area === 'chat' && !cur.meta.public) router.replace({ name: 'chat-login' })
}, 'chat')

onLocked(() => {
  if (chat.me) chat.locked = true
}, 'chat')
