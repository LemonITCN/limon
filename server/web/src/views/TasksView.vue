<script setup lang="ts">
import { onMounted, ref } from 'vue'
import { RefreshCw } from 'lucide-vue-next'
import * as api from '@/api'
import InfoTip from '@/components/InfoTip.vue'
import { dateTime, permissionLabel } from '@/utils/format'

const rows = ref<api.Task[]>([])
const users = ref<api.AdminUser[]>([])
const workers = ref<api.Worker[]>([])
const loading = ref(false)

async function load() {
  loading.value = true
  try {
    ;[rows.value, users.value, workers.value] = await Promise.all([api.tasks(), api.users(), api.workers()])
  } catch {
    /* 已统一提示 */
  } finally {
    loading.value = false
  }
}
onMounted(load)

const userName = (id: string) => users.value.find((u) => u.id === id)?.username ?? id.slice(0, 8)
const workerName = (id: string) => workers.value.find((w) => w.id === id)?.name ?? id.slice(0, 8)

function scheduleText(s: api.Schedule) {
  if (s.kind === 'cron') return `cron ${s.expr}${s.tz ? `（${s.tz}）` : ''}`
  if (s.kind === 'interval') return s.minutes % 60 === 0 ? `每 ${s.minutes / 60} 小时` : `每 ${s.minutes} 分钟`
  return `一次 ${dateTime(s.at)}`
}

const runLabel: Record<string, [string, string]> = {
  running: ['运行中', 'warn'],
  success: ['成功', 'ok'],
  failed: ['失败', 'bad'],
  skipped: ['跳过', ''],
  cancelled: ['已取消', ''],
}

const columns = [
  { title: '任务', key: 'name', width: 180 },
  { title: '用户', key: 'user', width: 110 },
  { title: '计划', key: 'schedule', width: 200 },
  { title: 'Worker', key: 'workers', width: 160 },
  { title: '下次执行', key: 'next', width: 150 },
  { title: '上次执行', key: 'last', width: 170 },
  { title: '状态', key: 'enabled', width: 80 },
]
</script>

<template>
  <div class="page">
    <div class="page-head">
      <h1>定时任务</h1>
      <InfoTip text="所有用户的定时任务，只读。任务由用户在客户端里创建和管理。" />
      <div class="spacer" />
      <a-button :loading="loading" @click="load"><RefreshCw :size="14" /><span>刷新</span></a-button>
    </div>
    <div class="panel flush">
      <a-table :columns="columns" :data-source="rows" row-key="id" :loading="loading" :pagination="{ pageSize: 20, hideOnSinglePage: true }" :scroll="{ x: 1000 }">
        <template #expandedRowRender="{ record }">
          <div class="detail">
            <div class="secondary small">模型 <span class="mono">{{ record.model.model_id }}</span> · {{ permissionLabel(record.permission) }} · 错过时{{ record.missed === 'skip' ? '跳过' : '补执行' }}{{ record.reuse_session ? ' · 沿用同一会话' : '' }}</div>
            <pre class="code-block">{{ record.prompt }}</pre>
            <div v-if="record.last_run?.error" class="err">{{ record.last_run.error }}</div>
          </div>
        </template>
        <template #bodyCell="{ column, record }">
          <template v-if="column.key === 'name'"><span class="tname">{{ record.name }}</span></template>
          <template v-else-if="column.key === 'user'">{{ userName(record.user_id) }}</template>
          <template v-else-if="column.key === 'schedule'"><span class="secondary">{{ scheduleText(record.schedule) }}</span></template>
          <template v-else-if="column.key === 'workers'">
            <span v-if="!record.workers.length" class="muted">—</span>
            <a-tag v-for="w in record.workers" :key="w" :bordered="false">{{ workerName(w) }}</a-tag>
          </template>
          <template v-else-if="column.key === 'next'"><span class="secondary">{{ dateTime(record.next_run_at) }}</span></template>
          <template v-else-if="column.key === 'last'">
            <template v-if="record.last_run">
              <span class="status" :class="runLabel[record.last_run.status]?.[1]">{{ runLabel[record.last_run.status]?.[0] ?? record.last_run.status }}</span>
              <div class="muted small">{{ dateTime(record.last_run.started_at) }}</div>
            </template>
            <span v-else class="muted">—</span>
          </template>
          <template v-else-if="column.key === 'enabled'">
            <span class="status" :class="record.enabled ? 'ok' : ''">{{ record.enabled ? '启用' : '停用' }}</span>
          </template>
        </template>
      </a-table>
    </div>
  </div>
</template>

<style scoped>
.tname {
  font-weight: 550;
  white-space: nowrap;
}
.small {
  font-size: 12px;
}
.detail {
  display: flex;
  flex-direction: column;
  gap: 8px;
}
.err {
  color: var(--lm-danger);
  font-size: 13px;
}
</style>
