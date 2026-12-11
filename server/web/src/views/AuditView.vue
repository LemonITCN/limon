<script setup lang="ts">
import { onMounted, ref } from 'vue'
import { RefreshCw } from 'lucide-vue-next'
import * as api from '@/api'
import { dateTime } from '@/utils/format'

const PAGE = 100
const rows = ref<api.AuditEntry[]>([])
const loading = ref(false)
const more = ref(false)

async function load(append = false) {
  loading.value = true
  try {
    const before = append && rows.value.length ? rows.value[rows.value.length - 1].id : undefined
    const r = await api.audit({ before, limit: PAGE })
    rows.value = append ? [...rows.value, ...r] : r
    more.value = r.length === PAGE
  } catch {
    /* 已统一提示 */
  } finally {
    loading.value = false
  }
}
onMounted(() => load())

const ACTIONS: Record<string, string> = {
  admin_login: '登录后台',
  login: '客户端登录',
  login_qr: '扫码确认登录',
  worker_qr_join: '扫码加入 worker',
  task_notes_edit: '修改任务笔记',
  task_data_edit: '修改任务数据',
  change_password: '修改密码',
  totp_enable: '开启两步验证',
  totp_disable: '关闭两步验证',
  worker_enroll: 'worker 加入',
  admin_change_password: '修改后台密码',
  user_create: '新建用户',
  user_update: '修改用户',
  user_delete: '删除用户',
  user_reset_password: '重置密码',
  user_reset_2fa: '重置两步验证',
  user_revoke_tokens: '注销用户登录',
  worker_update: '修改 worker',
  worker_delete: '删除 worker',
  worker_upgrade: '升级 worker',
  worker_mcp_add: '添加 worker MCP',
  worker_mcp_update: '修改 worker MCP',
  worker_mcp_delete: '删除 worker MCP',
  enrollment_create: '生成注册码',
  server_mcp_add: '添加服务器 MCP',
  server_mcp_update: '修改服务器 MCP',
  server_mcp_delete: '删除服务器 MCP',
  provider_add: '添加供应商',
  provider_update: '修改供应商',
  provider_update_key: '更换供应商 Key',
  provider_delete: '删除供应商',
  session_view: '查看会话',
  settings_update: '修改设置',
  agent_create: '新建智能体',
  agent_update: '修改智能体',
  agent_delete: '删除智能体',
  skill_create: '新建 Skill',
  skill_update: '修改 Skill',
  skill_delete: '删除 Skill',
  skill_import: '导入 Skill',
  memory_clear: '清空记忆',
  enrollment_delete: '撤销注册码',
  server_update: '升级服务器',
}
const DANGER = new Set(['user_delete', 'worker_delete', 'provider_delete', 'provider_update_key', 'server_update', 'user_reset_2fa'])

const columns = [
  { title: '时间', key: 'at', width: 180 },
  { title: '操作人', key: 'actor', width: 140 },
  { title: '操作', key: 'action', width: 200 },
  { title: '对象', key: 'target' },
  { title: 'IP', key: 'ip', width: 160 },
]
</script>

<template>
  <div class="page">
    <div class="page-head">
      <h1>审计日志</h1>
      <div class="spacer" />
      <a-button :loading="loading" @click="load()"><RefreshCw :size="14" /><span>刷新</span></a-button>
    </div>
    <div class="panel flush">
      <a-table :columns="columns" :data-source="rows" row-key="id" :loading="loading" :pagination="{ pageSize: 50, hideOnSinglePage: true, showSizeChanger: false }" :scroll="{ x: 860 }">
        <template #bodyCell="{ column, record }">
          <template v-if="column.key === 'at'"><span class="secondary num">{{ dateTime(record.at, true) }}</span></template>
          <template v-else-if="column.key === 'actor'">{{ record.actor || '—' }}</template>
          <template v-else-if="column.key === 'action'">
            <a-tooltip :title="record.action">
              <a-tag :bordered="false" :color="DANGER.has(record.action) ? 'red' : undefined">{{ ACTIONS[record.action] ?? record.action }}</a-tag>
            </a-tooltip>
          </template>
          <template v-else-if="column.key === 'target'">
            <span class="mono secondary">{{ record.target || '—' }}</span>
            <span v-if="record.detail" class="muted"> · {{ record.detail }}</span>
          </template>
          <template v-else-if="column.key === 'ip'"><span class="mono secondary">{{ record.ip || '—' }}</span></template>
        </template>
      </a-table>
      <div v-if="more" class="more"><a-button :loading="loading" @click="load(true)">加载更多</a-button></div>
    </div>
  </div>
</template>

<style scoped>
.more {
  display: flex;
  justify-content: center;
  padding: 12px;
  border-top: 1px solid var(--lm-border);
}
</style>
