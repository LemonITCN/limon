<script setup lang="ts">
import { onBeforeUnmount, onMounted, ref, type Component } from 'vue'
import { useRouter } from 'vue-router'
import { AlertTriangle, Bell, CheckCheck, CircleCheck, CircleX, ShieldAlert } from 'lucide-vue-next'
import PageHeader from '../components/PageHeader.vue'
import Mascot from '../components/Mascot.vue'
import * as api from '../api'
import { chat, onNotification } from '../store'
import { timeLabel } from '../util'
import { stripMarkdown } from '@/utils/markdown'

// 通知（docs/ui.md 3.8）：未读加粗 + 左侧主色竖条；点进入对应会话并标为已读
const router = useRouter()
const items = ref<api.Notification[]>([])
const loading = ref(false)
const more = ref(false)

async function load(reset = true) {
  loading.value = true
  try {
    const before = reset || !items.value.length ? undefined : items.value[items.value.length - 1].created_at
    const r = await api.notifications(before)
    items.value = reset ? r.items : items.value.concat(r.items)
    more.value = r.items.length >= 50
    chat.unread = r.unread
  } catch {
    /* 已统一提示 */
  } finally {
    loading.value = false
  }
}
onMounted(() => load())
const off = onNotification((n) => items.value.unshift(n))
onBeforeUnmount(off)

const ICONS: Record<string, Component> = { task_done: CircleCheck, task_failed: CircleX, confirm: ShieldAlert, session_error: AlertTriangle }

async function open(n: api.Notification) {
  if (!n.read) {
    n.read = true
    chat.unread = Math.max(0, chat.unread - 1)
    api.readNotifications({ ids: [n.id] }).catch(() => undefined)
  }
  if (n.session_id) router.push('/c/' + n.session_id)
  else if (n.task_id) router.push('/tasks')
}

async function readAll() {
  try {
    await api.readNotifications({ all: true })
    items.value.forEach((n) => (n.read = true))
    chat.unread = 0
  } catch {
    /* 已统一提示 */
  }
}
</script>

<template>
  <div class="cpage">
    <PageHeader title="通知">
      <a-button :disabled="!chat.unread" @click="readAll"><CheckCheck :size="15" /><span>全部已读</span></a-button>
    </PageHeader>
    <div class="scroll">
      <div class="list">
        <div v-if="loading && !items.length" class="empty"><a-spin /></div>
        <div v-else-if="!items.length" class="empty">
          <Mascot :size="72" />
          <div>没有通知</div>
        </div>
        <button v-for="n in items" :key="n.id" type="button" class="item" :class="{ unread: !n.read, [n.kind]: true }" @click="open(n)">
          <span class="ic"><component :is="ICONS[n.kind] ?? Bell" :size="18" /></span>
          <span class="main">
            <span class="head">
              <span class="title">{{ n.title }}</span>
              <span class="time">{{ timeLabel(n.created_at) }}</span>
            </span>
            <span v-if="n.body" class="body">{{ stripMarkdown(n.body) }}</span>
          </span>
        </button>
        <div v-if="more" class="more"><a-button :loading="loading" @click="load(false)">加载更多</a-button></div>
      </div>
    </div>
  </div>
</template>

<style scoped>
.cpage {
  display: flex;
  flex-direction: column;
  height: 100%;
  min-height: 0;
}
.scroll {
  flex: 1;
  min-height: 0;
  overflow-y: auto;
}
.list {
  max-width: 760px;
  margin: 0 auto;
  padding: 16px;
}
.empty {
  display: flex;
  flex-direction: column;
  align-items: center;
  gap: 10px;
  padding: 80px 0;
  color: var(--lm-text-3);
}
.item {
  position: relative;
  display: flex;
  gap: 12px;
  width: 100%;
  padding: 14px 16px;
  margin-bottom: 8px;
  border: 1px solid var(--lm-border);
  border-radius: 12px;
  background: var(--ch-main);
  color: var(--lm-text);
  text-align: left;
  cursor: pointer;
  overflow: hidden;
}
.item:hover {
  background: var(--ch-hover);
}
.item.unread::before {
  content: '';
  position: absolute;
  left: 0;
  top: 0;
  bottom: 0;
  width: 3px;
  background: var(--lm-brand);
}
.ic {
  flex: none;
  color: var(--lm-text-2);
  padding-top: 1px;
}
.task_done .ic {
  color: var(--lm-success);
}
.task_failed .ic,
.session_error .ic {
  color: var(--lm-danger);
}
.confirm .ic {
  color: var(--lm-warning);
}
.main {
  flex: 1;
  min-width: 0;
  display: flex;
  flex-direction: column;
  gap: 3px;
}
.head {
  display: flex;
  align-items: baseline;
  gap: 10px;
}
.title {
  flex: 1;
  min-width: 0;
  font-size: 14px;
}
.unread .title {
  font-weight: 650;
}
.time {
  flex: none;
  font-size: 12px;
  color: var(--lm-text-3);
}
.body {
  font-size: 13px;
  color: var(--lm-text-2);
  white-space: pre-line;
  word-break: break-word;
}
.more {
  text-align: center;
  padding: 8px 0;
}
</style>
