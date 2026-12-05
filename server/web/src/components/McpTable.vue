<script setup lang="ts">
import type { McpServer } from '@/api'

// MCP 列表；readonly 时只看不改
const props = defineProps<{
  rows: McpServer[]
  loading?: boolean
  readonly?: boolean
  /** 显示「可用范围」列（服务器全局 MCP） */
  grants?: boolean
  /** 显示「所属用户」列（用户私有 MCP） */
  owner?: boolean
  userName?: (id: string) => string
}>()
const emit = defineEmits<{ edit: [McpServer]; remove: [McpServer]; toggle: [McpServer, boolean] }>()

const stateLabel: Record<string, [string, string]> = {
  connected: ['已连接', 'ok'],
  connecting: ['连接中', 'warn'],
  error: ['出错', 'bad'],
  disabled: ['已停用', ''],
  offline: ['离线', ''],
}

const columns = [
  { title: '名字', key: 'name', width: 170 },
  { title: '传输', key: 'transport', width: 80 },
  { title: '地址 / 命令', key: 'target', width: 260 },
  ...(props.owner ? [{ title: '所属用户', key: 'owner', width: 120 }] : []),
  ...(props.grants ? [{ title: '可用范围', key: 'grants', width: 140 }] : []),
  { title: '状态', key: 'status', width: 170 },
  { title: '工具', key: 'tools', width: 70 },
  ...(props.readonly ? [] : [{ title: '启用', key: 'enabled', width: 70 }, { title: '', key: 'ops', width: 130, align: 'right' as const, fixed: (window.innerWidth >= 720 ? 'right' : undefined) as 'right' | undefined }]),
]
</script>

<template>
  <a-table :columns="columns" :data-source="rows" row-key="id" :loading="loading" :pagination="{ pageSize: 20, hideOnSinglePage: true }" size="middle" :scroll="{ x: 980 }">
    <template #bodyCell="{ column, record }">
      <template v-if="column.key === 'name'">
        <span class="name">{{ record.name }}</span>
        <a-tag v-if="record.trusted" :bordered="false" color="gold" class="tag">信任</a-tag>
      </template>
      <template v-else-if="column.key === 'transport'">
        <span class="secondary">{{ record.transport === 'http' ? 'HTTP' : 'stdio' }}</span>
      </template>
      <template v-else-if="column.key === 'target'">
        <code class="mono target">{{ record.transport === 'http' ? record.url : [record.command, ...record.args].join(' ') }}</code>
      </template>
      <template v-else-if="column.key === 'owner'">
        {{ record.owner_id && userName ? userName(record.owner_id) : '—' }}
      </template>
      <template v-else-if="column.key === 'grants'">
        <span v-if="record.all_users">所有用户</span>
        <a-tooltip v-else :title="(record.users ?? []).map((u: string) => userName?.(u) ?? u).join('、') || '无'">
          <span>{{ (record.users ?? []).length }} 个用户</span>
        </a-tooltip>
      </template>
      <template v-else-if="column.key === 'status'">
        <span class="status" :class="stateLabel[record.status.state]?.[1]">{{ stateLabel[record.status.state]?.[0] ?? record.status.state }}</span>
        <div v-if="record.status.error" class="err" :title="record.status.error">{{ record.status.error }}</div>
      </template>
      <template v-else-if="column.key === 'tools'">
        <a-popover v-if="record.status.tools.length" trigger="click" placement="left">
          <template #content>
            <div class="tools">
              <div v-for="t in record.status.tools" :key="t.name" class="tool">
                <code class="mono">{{ t.name }}</code>
                <div v-if="t.description" class="secondary">{{ t.description }}</div>
              </div>
            </div>
          </template>
          <a>{{ record.status.tools.length }}</a>
        </a-popover>
        <span v-else class="muted">0</span>
      </template>
      <template v-else-if="column.key === 'enabled'">
        <a-switch size="small" :checked="record.enabled" @change="(v: any) => emit('toggle', record as McpServer, !!v)" />
      </template>
      <template v-else-if="column.key === 'ops'">
        <a-space :size="4">
          <a-button size="small" @click="emit('edit', record as McpServer)">编辑</a-button>
          <a-button size="small" danger @click="emit('remove', record as McpServer)">删除</a-button>
        </a-space>
      </template>
    </template>
  </a-table>
</template>

<style scoped>
.name {
  font-weight: 550;
  white-space: nowrap;
}
.tag {
  margin-left: 6px;
}
.target {
  display: block;
  max-width: 100%;
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
  vertical-align: bottom;
  color: var(--lm-text-2);
}
.err {
  color: var(--lm-danger);
  font-size: 12px;
  max-width: 200px;
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
}
.tools {
  max-width: 380px;
  max-height: 360px;
  overflow: auto;
  display: flex;
  flex-direction: column;
  gap: 8px;
}
.tool .secondary {
  font-size: 12px;
}
</style>
