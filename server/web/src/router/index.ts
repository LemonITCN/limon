import { createRouter, createWebHistory } from 'vue-router'
import { onPasswordChangeRequired, onUnauthorized } from '@/api'
import { clearSession, restoreSession, session } from '@/stores/session'

declare module 'vue-router' {
  interface RouteMeta {
    title?: string
    public?: boolean
  }
}

export const router = createRouter({
  history: createWebHistory(),
  routes: [
    { path: '/setup', name: 'setup', component: () => import('@/views/SetupView.vue'), meta: { public: true, title: '初始化' } },
    { path: '/login', name: 'login', component: () => import('@/views/LoginView.vue'), meta: { public: true, title: '登录' } },
    { path: '/change-password', name: 'change-password', component: () => import('@/views/ChangePasswordView.vue'), meta: { title: '修改密码' } },
    {
      path: '/',
      component: () => import('@/layouts/AdminLayout.vue'),
      children: [
        { path: '', name: 'overview', component: () => import('@/views/OverviewView.vue'), meta: { title: '概览' } },
        { path: 'users', name: 'users', component: () => import('@/views/UsersView.vue'), meta: { title: '用户' } },
        { path: 'workers', name: 'workers', component: () => import('@/views/WorkersView.vue'), meta: { title: 'Worker' } },
        { path: 'mcp', name: 'mcp', component: () => import('@/views/McpView.vue'), meta: { title: 'MCP 插件' } },
        { path: 'agents', name: 'agents', component: () => import('@/views/AgentsView.vue'), meta: { title: '智能体' } },
        { path: 'skills', name: 'skills', component: () => import('@/views/SkillsView.vue'), meta: { title: 'Skills' } },
        { path: 'providers', name: 'providers', component: () => import('@/views/ProvidersView.vue'), meta: { title: '模型供应商' } },
        { path: 'sessions', name: 'sessions', component: () => import('@/views/SessionsView.vue'), meta: { title: '会话审计' } },
        { path: 'tasks', name: 'tasks', component: () => import('@/views/TasksView.vue'), meta: { title: '定时任务' } },
        { path: 'usage', name: 'usage', component: () => import('@/views/UsageView.vue'), meta: { title: '用量' } },
        { path: 'settings', name: 'settings', component: () => import('@/views/SettingsView.vue'), meta: { title: '设置' } },
        { path: 'audit', name: 'audit', component: () => import('@/views/AuditView.vue'), meta: { title: '审计日志' } },
        { path: 'server', name: 'server', component: () => import('@/views/ServerView.vue'), meta: { title: '服务器与账号' } },
      ],
    },
    { path: '/:rest(.*)*', redirect: '/' },
  ],
})

router.beforeEach(async (to) => {
  if (to.meta.public) return true
  if (await restoreSession()) {
    if (session.mustChange && to.name !== 'change-password') return { name: 'change-password' }
    if (!session.mustChange && to.name === 'change-password') return '/'
    return true
  }
  return { name: 'login', query: to.fullPath !== '/' ? { next: to.fullPath } : undefined }
})

router.afterEach((to) => {
  document.title = to.meta.title ? `${to.meta.title} · Limon` : 'Limon 管理后台'
})

// 任何接口返回 password_change_required：去改密码
onPasswordChangeRequired(() => {
  session.mustChange = true
  if (router.currentRoute.value.name !== 'change-password') router.replace({ name: 'change-password' })
})

// 任何接口返回 401：登录已失效，回登录页
onUnauthorized(() => {
  const was = !!session.user
  clearSession()
  const cur = router.currentRoute.value
  if (!cur.meta.public) router.replace({ name: 'login', query: was ? { expired: '1', next: cur.fullPath } : { next: cur.fullPath } })
})
