<script setup lang="ts">
import { computed, onMounted, ref, watch } from 'vue'
import dayjs, { type Dayjs } from 'dayjs'
import { RefreshCw } from 'lucide-vue-next'
import * as api from '@/api'
import { num } from '@/utils/format'

const group = ref<'user' | 'model' | 'day'>('user')
const range = ref<[Dayjs, Dayjs]>([dayjs().subtract(29, 'day').startOf('day'), dayjs().endOf('day')])
const rows = ref<api.UsageRow[]>([])
const providers = ref<api.Provider[]>([])
const loading = ref(false)

async function load() {
  loading.value = true
  try {
    rows.value = await api.usage({ group: group.value, from: range.value?.[0]?.startOf('day').valueOf(), to: range.value?.[1]?.endOf('day').valueOf() })
  } catch {
    /* 已统一提示 */
  } finally {
    loading.value = false
  }
}
onMounted(async () => {
  load()
  try {
    providers.value = await api.providers()
  } catch {
    /* 已统一提示 */
  }
})
watch([group, range], load)

const presets: { label: string; value: [Dayjs, Dayjs] }[] = [
  { label: '今天', value: [dayjs().startOf('day'), dayjs().endOf('day')] },
  { label: '最近 7 天', value: [dayjs().subtract(6, 'day').startOf('day'), dayjs().endOf('day')] },
  { label: '最近 30 天', value: [dayjs().subtract(29, 'day').startOf('day'), dayjs().endOf('day')] },
  { label: '最近 90 天', value: [dayjs().subtract(89, 'day').startOf('day'), dayjs().endOf('day')] },
]

// 按模型分组时服务器返回「供应商ID / 模型ID」，换成供应商名字
function keyText(k: string) {
  if (group.value !== 'model') return k
  const i = k.indexOf(' / ')
  if (i < 0) return k
  const p = providers.value.find((x) => x.id === k.slice(0, i))
  return p ? `${p.name} / ${k.slice(i + 3)}` : k
}

const keyTitle = computed(() => ({ user: '用户', model: '供应商 / 模型', day: '日期' })[group.value])
const columns = computed(() => [
  { title: keyTitle.value, key: 'key', dataIndex: 'key', sorter: (a: api.UsageRow, b: api.UsageRow) => a.key.localeCompare(b.key) },
  { title: '输入 token', key: 'prompt', dataIndex: 'prompt', align: 'right' as const, width: 150, sorter: (a: api.UsageRow, b: api.UsageRow) => a.prompt - b.prompt },
  { title: '输出 token', key: 'completion', dataIndex: 'completion', align: 'right' as const, width: 150, sorter: (a: api.UsageRow, b: api.UsageRow) => a.completion - b.completion },
  { title: '调用次数', key: 'calls', dataIndex: 'calls', align: 'right' as const, width: 120, sorter: (a: api.UsageRow, b: api.UsageRow) => a.calls - b.calls },
])
const total = computed(() => rows.value.reduce((s, r) => ({ prompt: s.prompt + r.prompt, completion: s.completion + r.completion, calls: s.calls + r.calls }), { prompt: 0, completion: 0, calls: 0 }))
</script>

<template>
  <div class="page">
    <div class="page-head">
      <h1>用量</h1>
      <div class="spacer" />
      <a-button :loading="loading" @click="load"><RefreshCw :size="14" /><span>刷新</span></a-button>
    </div>
    <div class="toolbar">
      <a-segmented v-model:value="group" :options="[{ value: 'user', label: '按用户' }, { value: 'model', label: '按模型' }, { value: 'day', label: '按日期' }]" />
      <a-range-picker v-model:value="range" :presets="presets" :allow-clear="false" />
    </div>
    <div class="panel flush">
      <a-table :columns="columns" :data-source="rows" row-key="key" :loading="loading" :pagination="{ pageSize: 31, hideOnSinglePage: true }">
        <template #bodyCell="{ column, record }">
          <template v-if="column.key === 'key'">
            <span :class="{ mono: group === 'model' }">{{ record.key ? keyText(record.key) : '（已删除）' }}</span>
          </template>
          <template v-else>
            <span class="num">{{ num(record[column.key as 'prompt']) }}</span>
          </template>
        </template>
        <template #summary>
          <a-table-summary-row v-if="rows.length > 1" class="sum">
            <a-table-summary-cell :index="0">合计</a-table-summary-cell>
            <a-table-summary-cell :index="1" align="right"><span class="num">{{ num(total.prompt) }}</span></a-table-summary-cell>
            <a-table-summary-cell :index="2" align="right"><span class="num">{{ num(total.completion) }}</span></a-table-summary-cell>
            <a-table-summary-cell :index="3" align="right"><span class="num">{{ num(total.calls) }}</span></a-table-summary-cell>
          </a-table-summary-row>
        </template>
      </a-table>
    </div>
  </div>
</template>

<style scoped>
.sum {
  font-weight: 600;
}
</style>
