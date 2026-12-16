<script setup lang="ts">
import { computed, h, reactive, ref, type Component } from 'vue'
import { useRoute, useRouter } from 'vue-router'
import {
  Bell,
  CalendarClock,
  Check,
  Clock,
  LogOut,
  Monitor,
  Moon,
  MoreHorizontal,
  PanelLeftClose,
  Pencil,
  Pin,
  PinOff,
  Search,
  Settings,
  ShieldCheck,
  SquarePen,
  Sun,
  Trash2,
} from 'lucide-vue-next'
import AgentBadge from '@/components/AgentBadge.vue'
import { prefs, type ThemeMode } from '@/stores/prefs'
import Mascot from './Mascot.vue'
import * as api from '../api'
import { agentOf, chat, loadSessions, resetChat, workerName } from '../store'
import { askDelete, askRename, togglePin } from '../actions'
import { groupSessions, timeLabel } from '../util'
import { setSideCollapsed, ui } from '../ui'

const route = useRoute()
const router = useRouter()
const q = ref('')

const filtered = computed(() => {
  const k = q.value.trim().toLowerCase()
  if (!k) return chat.sessions
  return chat.sessions.filter((s) => (s.title || '新会话').toLowerCase().includes(k) || s.last_message_preview.toLowerCase().includes(k))
})
const groups = computed(() => groupSessions(filtered.value))
const activeId = computed(() => (route.name === 'chat-session' ? String(route.params.id) : ''))

function go(path: string) {
  ui.drawer = false
  if (route.fullPath !== path) router.push(path)
}

function onScroll(e: Event) {
  const el = e.target as HTMLElement
  if (chat.sessionsMore && !chat.sessionsLoading && el.scrollTop + el.clientHeight > el.scrollHeight - 160) loadSessions()
}

const icon = (c: Component) => () => h(c, { size: 15, strokeWidth: 1.8 })

/** 菜单开着的那一行：鼠标移开后「更多」按钮也要留着，不然弹出的菜单失去参照会跑到左上角 */
const menuOpen = reactive({ more: '', ctx: '' })
function onMenuOpen(which: 'more' | 'ctx', id: string, open: boolean) {
  if (open) menuOpen[which] = id
  else if (menuOpen[which] === id) menuOpen[which] = ''
}

function menuFor(s: api.Session) {
  return {
    items: [
      { key: 'pin', icon: icon(s.pinned ? PinOff : Pin), label: s.pinned ? '取消置顶' : '置顶' },
      { key: 'rename', icon: icon(Pencil), label: '重命名' },
      { type: 'divider' as const },
      { key: 'delete', icon: icon(Trash2), label: '删除', danger: true },
    ],
    onClick: async (info: { key: string | number; domEvent?: Event }) => {
      info.domEvent?.stopPropagation()
      const k = String(info.key)
      if (k === 'pin') togglePin(s)
      else if (k === 'rename') askRename(s)
      else if (k === 'delete') {
        if ((await askDelete(s)) && activeId.value === s.id) router.replace('/')
      }
    },
  }
}

function statusOf(s: api.Session): 'running' | 'confirm' | 'error' | '' {
  if (s.status === 'running') return 'running'
  if (s.status === 'waiting_confirm') return 'confirm'
  if (s.status === 'error') return 'error'
  return ''
}

const name = computed(() => chat.me?.user.display_name || chat.me?.user.username || '')
const initial = computed(() => (name.value || '?').slice(0, 1).toUpperCase())

const themeOptions: { key: ThemeMode; label: string; icon: Component }[] = [
  { key: 'system', label: '跟随系统', icon: Monitor },
  { key: 'light', label: '浅色', icon: Sun },
  { key: 'dark', label: '深色', icon: Moon },
]
const accountMenu = computed(() => ({
  items: [
    { key: 'settings', icon: icon(Settings), label: '设置' },
    {
      key: 'theme',
      icon: icon(prefs.theme === 'dark' ? Moon : prefs.theme === 'light' ? Sun : Monitor),
      label: '外观',
      children: themeOptions.map((o) => ({ key: 'theme:' + o.key, icon: icon(o.icon), label: o.label, extra: prefs.theme === o.key ? h(Check, { size: 14 }) : undefined })),
    },
    ...(chat.me?.user.role === 'admin' ? [{ key: 'admin', icon: icon(ShieldCheck), label: '管理后台' }] : []),
    { type: 'divider' as const },
    { key: 'logout', icon: icon(LogOut), label: '退出登录', danger: true },
  ],
  onClick: async (info: { key: string | number }) => {
    const k = String(info.key)
    if (k === 'settings') go('/settings')
    else if (k.startsWith('theme:')) prefs.theme = k.slice(6) as ThemeMode
    else if (k === 'admin') window.open('/admin', '_blank', 'noopener')
    else if (k === 'logout') {
      try {
        await api.logout()
      } catch {
        /* 过期也照样退出 */
      }
      resetChat()
      router.replace('/login')
    }
  },
}))
</script>

<template>
  <div class="side-inner">
    <div class="top">
      <div class="brand" @click="go('/')">
        <Mascot :size="26" />
        <span class="brand-name">Limon</span>
      </div>
      <a-tooltip v-if="!ui.narrow" title="收起侧栏" placement="right">
        <button type="button" class="icon-btn" aria-label="收起侧栏" @click="setSideCollapsed(true)"><PanelLeftClose :size="17" /></button>
      </a-tooltip>
    </div>

    <button type="button" class="new-btn" @click="go('/')">
      <SquarePen :size="16" />
      <span>新会话</span>
    </button>

    <div class="search">
      <a-input v-model:value="q" placeholder="搜索会话" allow-clear size="middle">
        <template #prefix><Search :size="14" class="muted-ic" /></template>
      </a-input>
    </div>

    <div class="list" @scroll.passive="onScroll">
      <div v-for="g in groups" :key="g.key" class="group">
        <div class="group-title">{{ g.label }}</div>
        <a-dropdown v-for="s in g.items" :key="s.id" :trigger="['contextmenu']" :menu="menuFor(s)" @open-change="(o: boolean) => onMenuOpen('ctx', s.id, o)">
          <div class="item" :class="{ active: s.id === activeId, 'menu-open': menuOpen.more === s.id || menuOpen.ctx === s.id, 'more-open': menuOpen.more === s.id }" role="link" tabindex="0" @click="go('/c/' + s.id)" @keydown.enter="go('/c/' + s.id)">
            <AgentBadge v-if="s.agent_id && agentOf(s.agent_id)" :icon="agentOf(s.agent_id)!.icon" :color="agentOf(s.agent_id)!.color" :size="18" class="item-agent" />
            <div class="item-main">
              <div class="item-title">
                <Clock v-if="s.source === 'task'" :size="12" class="task-ic" />
                <span class="t">{{ s.title || '新会话' }}</span>
              </div>
              <div v-if="s.workers.length" class="item-sub">
                <span v-for="w in s.workers.slice(0, 2)" :key="w" class="wtag"><Monitor :size="10" />{{ workerName(w).slice(0, 6) }}</span>
                <span v-if="s.workers.length > 2" class="wtag">+{{ s.workers.length - 2 }}</span>
              </div>
            </div>
            <div class="item-side">
              <span class="state">
                <span v-if="statusOf(s) === 'running'" class="spin" role="img" aria-label="运行中" />
                <span v-else-if="statusOf(s)" class="dot" :class="statusOf(s)" role="img" :aria-label="statusOf(s) === 'confirm' ? '等待确认' : '出错'" />
                <span v-else class="time">{{ timeLabel(s.updated_at) }}</span>
              </span>
              <a-dropdown :trigger="['click']" :menu="menuFor(s)" placement="bottomRight" @open-change="(o: boolean) => onMenuOpen('more', s.id, o)">
                <button type="button" class="more" aria-label="更多" @click.stop><MoreHorizontal :size="16" /></button>
              </a-dropdown>
            </div>
          </div>
        </a-dropdown>
      </div>
      <div v-if="!chat.sessions.length && !chat.sessionsLoading" class="empty">还没有会话</div>
      <div v-else-if="q && !filtered.length" class="empty">没有找到</div>
      <div v-if="chat.sessionsMore" class="more-row">
        <a-button type="link" size="small" :loading="chat.sessionsLoading" @click="loadSessions()">加载更多</a-button>
      </div>
    </div>

    <div class="foot">
      <button type="button" class="nav" :class="{ on: route.name === 'chat-workers' }" @click="go('/workers')">
        <Monitor :size="16" /><span>Worker</span>
        <span v-if="chat.workers.length" class="wcount">{{ chat.workers.filter((w) => w.online).length }}/{{ chat.workers.length }}</span>
      </button>
      <button type="button" class="nav" :class="{ on: route.name === 'chat-tasks' }" @click="go('/tasks')"><CalendarClock :size="16" /><span>定时任务</span></button>
      <button type="button" class="nav" :class="{ on: route.name === 'chat-notifications' }" @click="go('/notifications')">
        <Bell :size="16" /><span>通知</span>
        <span v-if="chat.unread" class="badge">{{ chat.unread > 99 ? '99+' : chat.unread }}</span>
      </button>
      <button type="button" class="nav" :class="{ on: route.name === 'chat-settings' }" @click="go('/settings')"><Settings :size="16" /><span>设置</span></button>
      <a-dropdown :trigger="['click']" :menu="accountMenu" placement="topLeft">
        <button type="button" class="account">
          <span class="avatar">{{ initial }}</span>
          <span class="who">{{ name }}</span>
          <MoreHorizontal :size="16" class="muted-ic" />
        </button>
      </a-dropdown>
    </div>
  </div>
</template>

<style scoped>
.side-inner {
  display: flex;
  flex-direction: column;
  height: 100%;
  background: var(--ch-side);
  color: var(--lm-text);
}
.top {
  display: flex;
  align-items: center;
  justify-content: space-between;
  height: 54px;
  padding: 0 10px 0 14px;
  flex: none;
}
.brand {
  display: flex;
  align-items: center;
  gap: 8px;
  cursor: pointer;
}
.brand-name {
  font-weight: 700;
  font-size: 16px;
}
.icon-btn {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  width: 32px;
  height: 32px;
  border: 0;
  border-radius: 8px;
  background: transparent;
  color: var(--lm-text-2);
  cursor: pointer;
}
.icon-btn:hover {
  background: var(--ch-hover);
  color: var(--lm-text);
}
.new-btn {
  display: flex;
  align-items: center;
  gap: 8px;
  margin: 2px 10px 8px;
  height: 38px;
  padding: 0 12px;
  border: 1px solid var(--lm-border);
  border-radius: 10px;
  background: var(--ch-main);
  color: var(--lm-text);
  font-size: 14px;
  font-weight: 550;
  cursor: pointer;
  flex: none;
}
.new-btn:hover {
  border-color: var(--lm-accent);
}
.search {
  padding: 0 10px 6px;
  flex: none;
}
.muted-ic {
  color: var(--lm-text-3);
  flex: none;
}
.list {
  flex: 1;
  min-height: 0;
  overflow-y: auto;
  padding: 0 6px 8px;
  scrollbar-width: thin;
}
.group-title {
  font-size: 12px;
  color: var(--lm-text-3);
  padding: 12px 10px 4px;
  font-weight: 550;
}
.item {
  position: relative;
  display: flex;
  align-items: center;
  gap: 8px;
  padding: 7px 8px 7px 10px;
  border-radius: 9px;
  cursor: pointer;
  outline: none;
}
.item:hover,
.item:focus-visible,
.item.menu-open {
  background: var(--ch-hover);
}
.item.active {
  background: var(--ch-active);
}
.item-agent {
  border-radius: 5px;
}
.item-main {
  flex: 1;
  min-width: 0;
}
.item-title {
  display: flex;
  align-items: center;
  gap: 4px;
  font-size: 13.5px;
  line-height: 1.4;
}
.item-title .t {
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
}
.task-ic {
  color: var(--lm-text-3);
  flex: none;
}
.wtag {
  display: inline-flex;
  align-items: center;
  gap: 2px;
  margin-right: 5px;
  color: var(--lm-text-2);
  vertical-align: -1px;
}
.item-sub {
  font-size: 12px;
  color: var(--lm-text-3);
  line-height: 1.4;
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
}
.item-side {
  position: relative;
  flex: none;
  display: flex;
  align-items: center;
  justify-content: flex-end;
  min-width: 28px;
  height: 24px;
}
/* 右侧平时显示状态（运行中 / 等待确认 / 出错）或时间；悬停、键盘聚焦、菜单开着时原地换成「更多」按钮，两者不同时出现 */
.state {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  min-width: 24px;
  height: 24px;
}
.time {
  font-size: 11.5px;
  color: var(--lm-text-3);
  white-space: nowrap;
  font-variant-numeric: tabular-nums;
}
.more {
  position: absolute;
  right: -2px;
  top: 0;
  display: none;
  align-items: center;
  justify-content: center;
  width: 28px;
  height: 24px;
  border: 0;
  border-radius: 6px;
  background: transparent;
  color: var(--lm-text-2);
  cursor: pointer;
}
.more:hover,
.item.more-open .more {
  background: var(--ch-active);
  color: var(--lm-text);
}
.more:focus-visible,
.item.menu-open .more {
  display: inline-flex;
}
.item-side:has(.more:focus-visible) .state,
.item.menu-open .state {
  visibility: hidden;
}
@media (hover: hover) {
  .item:hover .more {
    display: inline-flex;
  }
  .item:hover .state {
    visibility: hidden;
  }
}
/* 触屏没有悬停：「更多」常驻，状态排在它左边，时间不显示 */
@media (hover: none) {
  .item-side {
    gap: 2px;
  }
  .more {
    display: inline-flex;
    position: static;
  }
  .state {
    visibility: visible !important;
    min-width: 0;
  }
  .state:has(.time) {
    display: none;
  }
}
.dot {
  width: 8px;
  height: 8px;
  border-radius: 50%;
}
.dot.confirm {
  background: var(--lm-warning);
}
.dot.error {
  background: var(--lm-danger);
}
.spin {
  width: 13px;
  height: 13px;
  border: 2px solid var(--lm-border);
  border-top-color: var(--lm-accent);
  border-radius: 50%;
  animation: spin 0.8s linear infinite;
}
@keyframes spin {
  to {
    transform: rotate(360deg);
  }
}
.empty {
  padding: 24px 10px;
  text-align: center;
  color: var(--lm-text-3);
  font-size: 13px;
}
.more-row {
  text-align: center;
  padding: 4px 0;
}
.foot {
  flex: none;
  border-top: 1px solid var(--lm-border);
  padding: 6px 6px 8px;
  display: flex;
  flex-direction: column;
  gap: 1px;
}
.nav {
  display: flex;
  align-items: center;
  gap: 10px;
  height: 36px;
  padding: 0 10px;
  border: 0;
  border-radius: 9px;
  background: transparent;
  color: var(--lm-text-2);
  font-size: 13.5px;
  cursor: pointer;
  text-align: left;
}
.nav:hover {
  background: var(--ch-hover);
  color: var(--lm-text);
}
.nav.on {
  background: var(--ch-active);
  color: var(--lm-text);
}
.wcount {
  margin-left: auto;
  font-size: 11.5px;
  color: var(--lm-text-3);
  font-variant-numeric: tabular-nums;
}
.badge {
  margin-left: auto;
  min-width: 18px;
  height: 18px;
  padding: 0 5px;
  border-radius: 9px;
  background: var(--lm-danger);
  color: #fff;
  font-size: 11px;
  line-height: 18px;
  text-align: center;
  font-weight: 600;
}
.account {
  display: flex;
  align-items: center;
  gap: 10px;
  height: 44px;
  margin-top: 4px;
  padding: 0 8px;
  border: 0;
  border-radius: 9px;
  background: transparent;
  color: var(--lm-text);
  cursor: pointer;
  text-align: left;
}
.account:hover {
  background: var(--ch-hover);
}
.avatar {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  width: 28px;
  height: 28px;
  border-radius: 50%;
  background: var(--lm-brand);
  color: var(--lm-on-brand);
  font-size: 12px;
  font-weight: 700;
  flex: none;
}
.who {
  flex: 1;
  min-width: 0;
  font-size: 13.5px;
  font-weight: 550;
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
}
</style>
