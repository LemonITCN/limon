<script setup lang="ts">
import { computed, onMounted, ref } from 'vue'
import { Plus, RefreshCw } from 'lucide-vue-next'
import * as api from '@/api'
import InfoTip from '@/components/InfoTip.vue'
import McpDrawer from '@/components/McpDrawer.vue'
import McpTable from '@/components/McpTable.vue'
import { confirm, toast } from '@/utils/feedback'

const tab = ref<'global' | 'user'>('global')
const globalRows = ref<api.McpServer[]>([])
const userRows = ref<api.McpServer[]>([])
const users = ref<api.AdminUser[]>([])
const loading = ref(false)

async function load() {
  loading.value = true
  try {
    const [g, u, us] = await Promise.all([api.serverMcp(), api.serverMcp('user'), api.users()])
    globalRows.value = g
    userRows.value = u
    users.value = us
  } catch {
    /* 已统一提示 */
  } finally {
    loading.value = false
  }
}
onMounted(load)

const userOptions = computed(() => users.value.map((u) => ({ value: u.id, label: u.display_name && u.display_name !== u.username ? `${u.username}（${u.display_name}）` : u.username })))
const userName = (id: string) => users.value.find((u) => u.id === id)?.username ?? id.slice(0, 8)

const drawerOpen = ref(false)
const editing = ref<api.McpServer | null>(null)
const busy = ref(false)

function openAdd() {
  editing.value = null
  drawerOpen.value = true
}
function openEdit(m: api.McpServer) {
  editing.value = m
  drawerOpen.value = true
}

function toInput(m: api.McpServer, patch: Partial<api.McpInput> = {}): api.McpInput {
  const { name, enabled, trusted, transport, command, args, env, cwd, url, headers, all_users, users } = m
  return { name, enabled, trusted, transport, command, args, env, cwd, url, headers, all_users: all_users ?? true, users: users ?? [], ...patch }
}

async function submit(input: api.McpInput) {
  busy.value = true
  try {
    if (editing.value) await api.putServerMcp(editing.value.id, input)
    else await api.addServerMcp(input)
    toast.success(editing.value ? '已保存' : '已添加')
    drawerOpen.value = false
    load()
  } catch {
    /* 已统一提示 */
  } finally {
    busy.value = false
  }
}

async function toggle(m: api.McpServer, on: boolean) {
  try {
    await api.putServerMcp(m.id, toInput(m, { enabled: on }))
    load()
  } catch {
    /* 已统一提示 */
  }
}

async function remove(m: api.McpServer) {
  if (!(await confirm({ title: `删除 MCP「${m.name}」？`, content: '所有用户都将不能再使用它的工具。', danger: true, okText: '删除' }))) return
  try {
    await api.delServerMcp(m.id)
    toast.success('已删除')
    load()
  } catch {
    /* 已统一提示 */
  }
}
</script>

<template>
  <div class="page">
    <div class="page-head">
      <h1>MCP 插件</h1>
      <InfoTip text="这里是运行在服务器上的 MCP，会话里所有用户（或指定用户）都能用。运行在某台电脑上的 MCP 到 Worker 页面管理。" />
      <div class="spacer" />
      <a-button :loading="loading" @click="load"><RefreshCw :size="14" /><span>刷新</span></a-button>
      <a-button v-if="tab === 'global'" type="primary" @click="openAdd"><Plus :size="15" /><span>添加 MCP</span></a-button>
    </div>

    <a-tabs v-model:active-key="tab">
      <a-tab-pane key="global" tab="服务器全局">
        <div class="panel flush">
          <McpTable :rows="globalRows" :loading="loading" grants :user-name="userName" @edit="openEdit" @remove="remove" @toggle="toggle" />
        </div>
      </a-tab-pane>
      <a-tab-pane key="user">
        <template #tab>
          用户私有
          <InfoTip text="用户在客户端里自己添加的 HTTP MCP，只对他本人可用。这里只读查看。" />
        </template>
        <div class="panel flush">
          <McpTable :rows="userRows" :loading="loading" readonly owner :user-name="userName" />
        </div>
      </a-tab-pane>
    </a-tabs>

    <McpDrawer v-model:open="drawerOpen" :editing="editing" grants :user-options="userOptions" :busy="busy" @submit="submit" />
  </div>
</template>
