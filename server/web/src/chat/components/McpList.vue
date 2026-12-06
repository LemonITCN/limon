<script setup lang="ts">
import { Pencil, Trash2 } from 'lucide-vue-next'
import type { McpServer } from '@/api'

// MCP 列表（网页聊天的设置与 Worker 详情）：名字、传输与地址、状态点与工具数、启用开关、编辑 / 删除。窄屏也不横向滚动。
defineProps<{ rows: McpServer[]; loading?: boolean; readonly?: boolean; empty?: string }>()
const emit = defineEmits<{ edit: [McpServer]; remove: [McpServer]; toggle: [McpServer, boolean] }>()

const STATE: Record<string, [string, string]> = {
  connected: ['已连接', 'ok'],
  connecting: ['连接中', 'warn'],
  error: ['出错', 'bad'],
  disabled: ['已停用', ''],
  offline: ['Worker 离线', ''],
}
function state(m: McpServer): [string, string] {
  if (!m.enabled) return ['已停用', '']
  return STATE[m.status?.state] ?? [m.status?.state || '—', '']
}
const target = (m: McpServer) => (m.transport === 'http' ? m.url : [m.command, ...(m.args ?? [])].join(' '))
</script>

<template>
  <div class="ml">
    <div v-if="loading && !rows.length" class="row muted"><a-spin size="small" /></div>
    <div v-else-if="!rows.length" class="row muted">{{ empty ?? '还没有 MCP' }}</div>
    <div v-for="m in rows" :key="m.id" class="row">
      <div class="main">
        <div class="top">
          <span class="name">{{ m.name }}</span>
          <span class="tr">{{ m.transport === 'http' ? 'HTTP' : 'stdio' }}</span>
          <span v-if="m.trusted" class="tr">信任</span>
        </div>
        <div class="target">{{ target(m) }}</div>
        <div class="st">
          <span class="status" :class="state(m)[1]">{{ state(m)[0] }}</span>
          <span v-if="m.status?.state === 'connected'" class="tools">{{ m.status.tools?.length ?? 0 }} 个工具</span>
        </div>
        <div v-if="m.enabled && m.status?.state === 'error' && m.status.error" class="err">{{ m.status.error }}</div>
      </div>
      <template v-if="!readonly">
        <a-switch size="small" :checked="m.enabled" :aria-label="m.enabled ? '停用' : '启用'" @change="(v: unknown) => emit('toggle', m, !!v)" />
        <a-tooltip title="编辑"><button type="button" class="ib" aria-label="编辑" @click="emit('edit', m)"><Pencil :size="15" /></button></a-tooltip>
        <a-tooltip title="删除"><button type="button" class="ib danger" aria-label="删除" @click="emit('remove', m)"><Trash2 :size="15" /></button></a-tooltip>
      </template>
    </div>
  </div>
</template>

<style scoped>
.row {
  display: flex;
  align-items: center;
  gap: 10px;
  padding: 12px 16px;
}
.row + .row {
  border-top: 1px solid var(--lm-border);
}
.muted {
  color: var(--lm-text-3);
  font-size: 13px;
}
.main {
  flex: 1;
  min-width: 0;
  display: flex;
  flex-direction: column;
  gap: 3px;
}
.top {
  display: flex;
  align-items: center;
  gap: 6px;
}
.name {
  font-weight: 600;
  font-size: 14px;
}
.tr {
  font-size: 11px;
  padding: 0 6px;
  border-radius: 5px;
  background: var(--lm-neutral-bg);
  color: var(--lm-text-2);
  line-height: 18px;
}
.target {
  font-family: var(--lm-mono);
  font-size: 12px;
  color: var(--lm-text-2);
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
}
.st {
  display: flex;
  align-items: center;
  gap: 10px;
  font-size: 12px;
}
.tools {
  color: var(--lm-text-3);
}
.err {
  font-size: 12px;
  color: var(--lm-danger);
  word-break: break-word;
}
.ib {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  width: 30px;
  height: 30px;
  border: 0;
  border-radius: 7px;
  background: transparent;
  color: var(--lm-text-2);
  cursor: pointer;
  flex: none;
}
.ib:hover {
  background: var(--ch-hover);
  color: var(--lm-text);
}
.ib.danger:hover {
  color: var(--lm-danger);
}
</style>
