<script setup lang="ts">
import { computed, onMounted, ref } from 'vue'
import { ArrowUpCircle, RefreshCw } from 'lucide-vue-next'
import * as api from '@/api'
import { confirm, toast } from '@/utils/feedback'
import { num } from '@/utils/format'

const data = ref<api.Overview | null>(null)
const loading = ref(false)
const updating = ref(false)

async function load() {
  loading.value = true
  try {
    data.value = await api.overview()
  } catch {
    /* 已统一提示 */
  } finally {
    loading.value = false
  }
}
onMounted(load)

const cards = computed(() => {
  const d = data.value
  if (!d) return []
  return [
    { label: '用户', value: num(d.users) },
    { label: 'Worker 在线 / 总数', value: `${num(d.workers_online)} / ${num(d.workers)}` },
    { label: '会话', value: num(d.sessions) },
    { label: '正在运行', value: num(d.running) },
    { label: '在线客户端', value: num(d.clients_online) },
    { label: '24 小时 token', value: num(d.tokens_24h.prompt + d.tokens_24h.completion), sub: `输入 ${num(d.tokens_24h.prompt)} · 输出 ${num(d.tokens_24h.completion)}` },
  ]
})

const hasUpdate = computed(() => !!data.value?.latest_version && data.value.latest_version !== data.value.version)

async function upgrade() {
  const ok = await confirm({
    title: `升级服务器到 v${data.value?.latest_version}？`,
    content: '升级完成后服务会自动重启，正在运行的会话会被中断。',
    okText: '升级',
  })
  if (!ok) return
  updating.value = true
  try {
    const r = await api.serverUpdate()
    toast.success(r.message)
  } catch {
    /* 已统一提示 */
  } finally {
    updating.value = false
  }
}
</script>

<template>
  <div class="page">
    <div class="page-head">
      <h1>概览</h1>
      <div class="spacer" />
      <a-button :loading="loading" @click="load"><RefreshCw :size="14" /><span>刷新</span></a-button>
    </div>

    <a-alert v-if="hasUpdate" type="info" show-icon class="update">
      <template #message>
        有新版本 v{{ data?.latest_version }}（当前 v{{ data?.version }}）
      </template>
      <template #action>
        <a-button type="primary" size="small" :loading="updating" @click="upgrade"><ArrowUpCircle :size="14" /><span>升级服务器</span></a-button>
      </template>
    </a-alert>

    <a-spin :spinning="loading && !data">
      <div class="cards">
        <div v-for="c in cards" :key="c.label" class="card">
          <div class="label">{{ c.label }}</div>
          <div class="value num">{{ c.value }}</div>
          <div v-if="c.sub" class="sub">{{ c.sub }}</div>
        </div>
      </div>
    </a-spin>
    <div v-if="data" class="ver muted">服务器版本 v{{ data.version }}</div>
  </div>
</template>

<style scoped>
.update {
  margin-bottom: 16px;
}
.cards {
  display: grid;
  grid-template-columns: repeat(auto-fill, minmax(210px, 1fr));
  gap: 14px;
  min-height: 100px;
}
.card {
  background: var(--lm-surface);
  border: 1px solid var(--lm-border);
  border-radius: 12px;
  padding: 16px 18px;
}
.label {
  font-size: 13px;
  color: var(--lm-text-2);
}
.value {
  font-size: 26px;
  font-weight: 650;
  margin-top: 6px;
  letter-spacing: -0.01em;
}
.sub {
  font-size: 12px;
  color: var(--lm-text-3);
  margin-top: 2px;
}
.ver {
  margin-top: 18px;
  font-size: 12.5px;
}
</style>
