<script setup lang="ts">
import { computed, onMounted, reactive, ref } from 'vue'
import { Plus } from 'lucide-vue-next'
import type { McpInput, McpServer as AdminMcp } from '@/api'
import InfoTip from '@/components/InfoTip.vue'
import McpList from '../components/McpList.vue'
import McpDrawer from '@/components/McpDrawer.vue'
import * as api from '../api'
import { confirm, toast } from '@/utils/feedback'

// MCP 插件（docs/ui.md 3.4）：上半「服务器提供」只读；下半「我的」私有 MCP（只能 HTTP）
const all = ref<api.McpServer[]>([])
const loading = ref(false)
async function load() {
  loading.value = true
  try {
    all.value = await api.myMcp()
  } catch {
    /* 已统一提示 */
  } finally {
    loading.value = false
  }
}
onMounted(load)
const global = computed(() => all.value.filter((m) => m.scope === 'global') as unknown as AdminMcp[])
const mine = computed(() => all.value.filter((m) => m.scope === 'user') as unknown as AdminMcp[])

const dr = reactive({ open: false, editing: null as AdminMcp | null, busy: false })
function openCreate() {
  dr.editing = null
  dr.open = true
}
async function submit(m: McpInput) {
  dr.busy = true
  const body = { ...m, transport: 'http' as const }
  delete (body as Partial<McpInput>).all_users
  delete (body as Partial<McpInput>).users
  try {
    if (dr.editing) await api.putMyMcp(dr.editing.id, body)
    else await api.addMyMcp(body)
    toast.success(dr.editing ? '已保存' : '已添加')
    dr.open = false
    load()
  } catch {
    /* 已统一提示 */
  } finally {
    dr.busy = false
  }
}
async function remove(m: AdminMcp) {
  if (!(await confirm({ title: `删除 MCP「${m.name}」？`, okText: '删除', danger: true }))) return
  try {
    await api.delMyMcp(m.id)
    load()
  } catch {
    /* 已统一提示 */
  }
}
async function toggle(m: AdminMcp, v: boolean) {
  try {
    await api.putMyMcp(m.id, { name: m.name, enabled: v, trusted: m.trusted, transport: m.transport, command: m.command, args: m.args, env: m.env, cwd: m.cwd, url: m.url, headers: m.headers })
    load()
  } catch {
    /* 已统一提示 */
  }
}
</script>

<template>
  <div>
    <h2 class="ch-h2">MCP 插件 <InfoTip text="MCP 插件给模型提供额外的工具。服务器提供的由管理员配置；你可以添加自己的 HTTP MCP，只有你能用。Worker 上的 MCP 在客户端的 Worker 详情里管理。" /></h2>
    <div class="ch-card-title">服务器提供</div>
    <div class="ch-card flush"><McpList :rows="global" :loading="loading" readonly empty="管理员没有配置" /></div>
    <div class="ch-card-title row">
      我的
      <span class="sp" />
      <a-button size="small" type="primary" @click="openCreate"><Plus :size="14" /><span>添加</span></a-button>
    </div>
    <div class="ch-card flush"><McpList :rows="mine" :loading="loading" empty="还没有私有 MCP" @edit="(m: AdminMcp) => ((dr.editing = m), (dr.open = true))" @remove="remove" @toggle="toggle" /></div>
    <McpDrawer v-model:open="dr.open" :editing="dr.editing" :busy="dr.busy" where="我的" http-only @submit="submit" />
  </div>
</template>

<style scoped>
.flush {
  overflow: hidden;
}
.row {
  display: flex;
  align-items: center;
}
.sp {
  flex: 1;
}
</style>
