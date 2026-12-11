<script setup lang="ts">
import { computed, h, onBeforeUnmount, onMounted, ref, type Component } from 'vue'
import { useRoute, useRouter } from 'vue-router'
import {
  Bot,
  BookOpen,
  CalendarClock,
  ChartColumn,
  Check,
  Cpu,
  LayoutDashboard,
  LogOut,
  Menu as MenuIcon,
  MessagesSquare,
  Monitor,
  Moon,
  PanelLeftClose,
  PanelLeftOpen,
  Plug,
  ScrollText,
  Server,
  Settings,
  Sparkles,
  Globe,
  Sun,
  SunMoon,
  UserRound,
  Users,
} from 'lucide-vue-next'
import * as api from '@/api'
import BrandLogo from '@/components/BrandLogo.vue'
import { prefs, type ThemeMode } from '@/stores/prefs'
import { clearSession, session } from '@/stores/session'

const route = useRoute()
const router = useRouter()

const icon = (c: Component) => () => h(c, { size: 16, strokeWidth: 1.8 })

const menuItems = [
  { key: '/admin', icon: icon(LayoutDashboard), label: '概览' },
  {
    type: 'group' as const,
    key: 'g1',
    label: '资源',
    children: [
      { key: '/admin/users', icon: icon(Users), label: '用户' },
      { key: '/admin/workers', icon: icon(Cpu), label: 'Worker' },
      { key: '/admin/mcp', icon: icon(Plug), label: 'MCP 插件' },
      { key: '/admin/agents', icon: icon(Bot), label: '智能体' },
      { key: '/admin/skills', icon: icon(BookOpen), label: 'Skills' },
      { key: '/admin/providers', icon: icon(Sparkles), label: '模型供应商' },
      { key: '/admin/search', icon: icon(Globe), label: '联网搜索' },
    ],
  },
  {
    type: 'group' as const,
    key: 'g2',
    label: '运行',
    children: [
      { key: '/admin/sessions', icon: icon(MessagesSquare), label: '会话审计' },
      { key: '/admin/tasks', icon: icon(CalendarClock), label: '定时任务' },
      { key: '/admin/usage', icon: icon(ChartColumn), label: '用量' },
    ],
  },
  {
    type: 'group' as const,
    key: 'g3',
    label: '系统',
    children: [
      { key: '/admin/settings', icon: icon(Settings), label: '设置' },
      { key: '/admin/audit', icon: icon(ScrollText), label: '审计日志' },
      { key: '/admin/server', icon: icon(Server), label: '服务器与账号' },
    ],
  },
]

const selected = computed(() => [route.path])
const drawerOpen = ref(false)

function onMenu(info: { key: string | number }) {
  drawerOpen.value = false
  const key = String(info.key)
  if (key !== route.path) router.push(key)
}

// 窄屏（< 1000）侧栏收进抽屉
const narrow = ref(window.innerWidth < 1000)
function onResize() {
  narrow.value = window.innerWidth < 1000
}
onMounted(() => window.addEventListener('resize', onResize))
onBeforeUnmount(() => window.removeEventListener('resize', onResize))

const version = ref('')
onMounted(async () => {
  try {
    version.value = (await api.serverInfo()).version
  } catch {
    /* 已统一提示 */
  }
})

const themeOptions: { key: ThemeMode; label: string; icon: Component }[] = [
  { key: 'system', label: '跟随系统', icon: Monitor },
  { key: 'light', label: '浅色', icon: Sun },
  { key: 'dark', label: '深色', icon: Moon },
]
const themeItems = computed(() =>
  themeOptions.map((o) => ({ key: o.key, icon: icon(o.icon), label: o.label, extra: prefs.theme === o.key ? h(Check, { size: 14 }) : undefined })),
)
function onTheme(info: { key: string | number }) {
  prefs.theme = String(info.key) as ThemeMode
}

const accountItems = [
  { key: 'account', icon: icon(UserRound), label: '我的账号' },
  { type: 'divider' as const },
  { key: 'logout', icon: icon(LogOut), label: '退出登录', danger: true },
]
async function onAccount(info: { key: string | number }) {
  const key = String(info.key)
  if (key === 'account') router.push('/admin/server')
  else if (key === 'logout') {
    try {
      await api.logout()
    } catch {
      /* 过期也照样退出 */
    }
    clearSession()
    router.replace({ name: 'login' })
  }
}

const name = computed(() => session.user?.display_name || session.user?.username || '')
const initial = computed(() => (name.value || '?').slice(0, 1).toUpperCase())
</script>

<template>
  <a-layout class="shell">
    <a-layout-sider
      v-if="!narrow"
      v-model:collapsed="prefs.siderCollapsed"
      :width="224"
      :collapsed-width="64"
      collapsible
      :trigger="null"
      theme="dark"
      class="sider"
    >
      <div class="brand" @click="router.push('/admin')">
        <BrandLogo :size="28" />
        <div v-if="!prefs.siderCollapsed" class="brand-text">
          <div class="brand-name">Limon</div>
          <div class="brand-sub">管理后台</div>
        </div>
      </div>
      <div class="menu-wrap">
        <a-menu mode="inline" theme="dark" :items="menuItems" :selected-keys="selected" @click="onMenu" />
      </div>
      <div class="sider-foot" :class="{ collapsed: prefs.siderCollapsed }">
        <span v-if="!prefs.siderCollapsed && version" class="ver">v{{ version }}</span>
        <button type="button" class="sider-btn" :aria-label="prefs.siderCollapsed ? '展开' : '收起'" @click="prefs.siderCollapsed = !prefs.siderCollapsed">
          <PanelLeftOpen v-if="prefs.siderCollapsed" :size="16" />
          <PanelLeftClose v-else :size="16" />
        </button>
      </div>
    </a-layout-sider>

    <a-drawer v-if="narrow" v-model:open="drawerOpen" placement="left" :size="240" :closable="false" class="nav-drawer" :styles="{ body: { padding: 0 } }">
      <div class="drawer-inner">
        <div class="brand">
          <BrandLogo :size="28" />
          <div class="brand-text">
            <div class="brand-name">Limon</div>
            <div class="brand-sub">管理后台</div>
          </div>
        </div>
        <div class="menu-wrap">
          <a-menu mode="inline" theme="dark" :items="menuItems" :selected-keys="selected" @click="onMenu" />
        </div>
        <div v-if="version" class="sider-foot"><span class="ver">v{{ version }}</span></div>
      </div>
    </a-drawer>

    <a-layout class="main">
      <header class="header">
        <button v-if="narrow" type="button" class="icon-btn" aria-label="菜单" @click="drawerOpen = true"><MenuIcon :size="18" /></button>
        <div class="title">{{ route.meta.title }}</div>
        <div class="spacer" />
        <a-dropdown :trigger="['click']" placement="bottomRight" :menu="{ items: themeItems, selectable: false }" @menu-click="onTheme">
          <button type="button" class="icon-btn" aria-label="外观"><SunMoon :size="17" /></button>
        </a-dropdown>
        <a-dropdown :trigger="['click']" placement="bottomRight" :menu="{ items: accountItems, selectable: false }" @menu-click="onAccount">
          <button type="button" class="account">
            <span class="avatar">{{ initial }}</span>
            <span class="who">{{ name }}</span>
          </button>
        </a-dropdown>
      </header>
      <a-layout-content class="content">
        <router-view v-slot="{ Component }">
          <transition name="page" mode="out-in">
            <component :is="Component" :key="route.path" />
          </transition>
        </router-view>
      </a-layout-content>
    </a-layout>
  </a-layout>
</template>

<style scoped>
.shell {
  min-height: 100vh;
}
.sider {
  position: sticky !important;
  top: 0;
  height: 100vh;
  background: var(--lm-sider-bg) !important;
  border-right: 1px solid var(--lm-sider-border);
}
.sider :deep(.ant-layout-sider-children) {
  display: flex;
  flex-direction: column;
}
.drawer-inner {
  display: flex;
  flex-direction: column;
  height: 100%;
  background: var(--lm-sider-bg);
}
.brand {
  display: flex;
  align-items: center;
  gap: 10px;
  height: 60px;
  padding: 0 18px;
  cursor: pointer;
  flex: none;
}
.sider.ant-layout-sider-collapsed .brand {
  justify-content: center;
  padding: 0;
}
.brand-name {
  font-weight: 700;
  font-size: 15px;
  line-height: 1.2;
  color: #f4f6f8;
}
.brand-sub {
  font-size: 11px;
  color: var(--lm-sider-text-2);
  margin-top: 1px;
}
.menu-wrap {
  flex: 1;
  overflow-y: auto;
  overflow-x: hidden;
  padding: 4px 0 12px;
  scrollbar-width: thin;
}
.menu-wrap :deep(.ant-menu) {
  border-inline-end: 0 !important;
  background: transparent;
}
.menu-wrap :deep(.ant-menu-item-group-title) {
  font-size: 11.5px;
  padding-top: 14px;
}
.menu-wrap :deep(.ant-menu-item .ant-menu-item-icon) {
  vertical-align: -3px;
}
.sider-foot {
  flex: none;
  display: flex;
  align-items: center;
  gap: 8px;
  height: 48px;
  padding: 0 12px 0 18px;
  border-top: 1px solid var(--lm-sider-border);
}
.sider-foot.collapsed {
  justify-content: center;
  padding: 0;
}
.ver {
  flex: 1;
  font-size: 11.5px;
  color: var(--lm-sider-text-2);
  font-family: var(--lm-mono);
}
.sider-btn {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  width: 30px;
  height: 30px;
  border: 0;
  border-radius: 7px;
  background: transparent;
  color: var(--lm-sider-text);
  cursor: pointer;
  transition: background-color 0.16s ease, color 0.16s ease;
}
.sider-btn:hover {
  background: rgba(255, 255, 255, 0.07);
  color: #fff;
}
.main {
  min-width: 0;
}
.header {
  display: flex;
  align-items: center;
  gap: 6px;
  position: sticky;
  top: 0;
  z-index: 20;
  height: 56px;
  padding: 0 16px 0 24px;
  background: color-mix(in srgb, var(--lm-surface) 90%, transparent);
  backdrop-filter: saturate(180%) blur(10px);
  border-bottom: 1px solid var(--lm-border);
}
.title {
  font-size: 14.5px;
  font-weight: 600;
  white-space: nowrap;
}
.spacer {
  flex: 1;
}
.icon-btn {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  width: 34px;
  height: 34px;
  border: 0;
  border-radius: 8px;
  background: transparent;
  color: var(--lm-text-2);
  cursor: pointer;
  transition: background-color 0.16s ease, color 0.16s ease;
}
.icon-btn:hover {
  background: var(--lm-hover);
  color: var(--lm-text);
}
.account {
  display: inline-flex;
  align-items: center;
  gap: 8px;
  height: 38px;
  padding: 0 10px 0 4px;
  border: 0;
  border-radius: 9px;
  background: transparent;
  cursor: pointer;
  color: var(--lm-text);
  font-size: 13.5px;
  font-weight: 550;
  transition: background-color 0.16s ease, color 0.16s ease;
}
.account:hover {
  background: var(--lm-hover);
}
.avatar {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  width: 28px;
  height: 28px;
  border-radius: 50%;
  font-size: 12px;
  font-weight: 700;
  background: var(--lm-brand);
  color: var(--lm-on-brand);
}
.content {
  min-width: 0;
}
/* 切换页面：淡入并轻微上移 */
.page-enter-active,
.page-leave-active {
  transition: opacity 0.18s ease, transform 0.18s ease;
}
.page-enter-from {
  opacity: 0;
  transform: translateY(6px);
}
.page-leave-to {
  opacity: 0;
}
@media (prefers-reduced-motion: reduce) {
  .page-enter-active,
  .page-leave-active {
    transition: none;
  }
}
.brand-text {
  animation: brand-in 0.2s ease;
}
@keyframes brand-in {
  from {
    opacity: 0;
    transform: translateX(-4px);
  }
}
@media (max-width: 600px) {
  .who {
    display: none;
  }
  .header {
    padding: 0 10px;
  }
}
</style>
