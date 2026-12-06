<script setup lang="ts">
import { computed, reactive, watch } from 'vue'
import type { McpInput, McpServer } from '@/api'
import InfoTip from '@/components/InfoTip.vue'
import KvEditor from '@/components/KvEditor.vue'

// MCP 服务器表单（worker 的 / 服务器全局的）
const props = defineProps<{
  open: boolean
  editing: McpServer | null
  /** 服务器全局 MCP：显示「所有用户可用 / 指定用户」 */
  grants?: boolean
  userOptions?: { value: string; label: string }[]
  busy?: boolean
  where?: string
  /** 只能 HTTP（用户私有 MCP） */
  httpOnly?: boolean
}>()
const emit = defineEmits<{ 'update:open': [boolean]; submit: [McpInput] }>()
const drawerSize = window.innerWidth < 600 ? '100%' : 520

const form = reactive({
  name: '',
  enabled: true,
  trusted: false,
  transport: 'stdio' as 'stdio' | 'http',
  command: '',
  argsText: '',
  env: [] as { key: string; value: string }[],
  cwd: '',
  url: '',
  headers: [] as { key: string; value: string }[],
  all_users: true,
  users: [] as string[],
})

watch(
  () => props.open,
  (o) => {
    if (!o) return
    const e = props.editing
    Object.assign(form, {
      name: e?.name ?? '',
      enabled: e?.enabled ?? true,
      trusted: e?.trusted ?? false,
      transport: props.httpOnly ? 'http' : (e?.transport ?? 'stdio'),
      command: e?.command ?? '',
      argsText: (e?.args ?? []).join('\n'),
      env: (e?.env ?? []).map((x) => ({ ...x })),
      cwd: e?.cwd ?? '',
      url: e?.url ?? '',
      headers: (e?.headers ?? []).map((x) => ({ ...x })),
      all_users: e?.all_users ?? true,
      users: [...(e?.users ?? [])],
    })
  },
  { immediate: true },
)

const canSave = computed(() => form.name.trim() && (form.transport === 'stdio' ? form.command.trim() : /^https?:\/\//.test(form.url.trim())))

function submit() {
  if (!canSave.value) return
  const clean = (l: { key: string; value: string }[]) => l.filter((x) => x.key.trim()).map((x) => ({ key: x.key.trim(), value: x.value }))
  const out: McpInput = {
    name: form.name.trim(),
    enabled: form.enabled,
    trusted: form.trusted,
    transport: form.transport,
    command: form.transport === 'stdio' ? form.command.trim() : '',
    args: form.transport === 'stdio' ? form.argsText.split('\n').map((s) => s.trim()).filter(Boolean) : [],
    env: form.transport === 'stdio' ? clean(form.env) : [],
    cwd: form.transport === 'stdio' ? form.cwd.trim() : '',
    url: form.transport === 'http' ? form.url.trim() : '',
    headers: form.transport === 'http' ? clean(form.headers) : [],
  }
  if (props.grants) {
    out.all_users = form.all_users
    out.users = form.all_users ? [] : form.users
  }
  emit('submit', out)
}
</script>

<template>
  <a-drawer :open="open" :title="(editing ? '编辑 MCP' : '添加 MCP') + (where ? ` · ${where}` : '')" :size="drawerSize" @update:open="(v: boolean) => emit('update:open', v)">
    <a-form layout="vertical">
      <a-form-item label="名字" required>
        <a-input v-model:value="form.name" :maxlength="60" placeholder="例如 github" />
      </a-form-item>
      <a-form-item v-if="!httpOnly" label="传输方式">
        <a-radio-group v-model:value="form.transport" option-type="button">
          <a-radio-button value="stdio">stdio（本地命令）</a-radio-button>
          <a-radio-button value="http">HTTP</a-radio-button>
        </a-radio-group>
      </a-form-item>
      <template v-if="form.transport === 'stdio'">
        <a-form-item label="命令" required>
          <a-input v-model:value="form.command" class="mono" placeholder="npx" />
        </a-form-item>
        <a-form-item>
          <template #label>参数 <InfoTip text="每行一个参数。" /></template>
          <a-textarea v-model:value="form.argsText" class="mono" :auto-size="{ minRows: 3, maxRows: 10 }" placeholder="-y&#10;@modelcontextprotocol/server-github" />
        </a-form-item>
        <a-form-item>
          <template #label>环境变量 <InfoTip text="已保存的值只显示前 4 位；保持不动就沿用原值。" /></template>
          <KvEditor v-model="form.env" key-placeholder="名称" value-placeholder="值" add-text="添加环境变量" />
        </a-form-item>
        <a-form-item label="工作目录">
          <a-input v-model:value="form.cwd" class="mono" placeholder="留空使用默认目录" />
        </a-form-item>
      </template>
      <template v-else>
        <a-form-item label="URL" required>
          <a-input v-model:value="form.url" class="mono" placeholder="https://example.com/mcp" />
        </a-form-item>
        <a-form-item>
          <template #label>请求头 <InfoTip text="已保存的值只显示前 4 位；保持不动就沿用原值。" /></template>
          <KvEditor v-model="form.headers" key-placeholder="Authorization" value-placeholder="Bearer ..." add-text="添加请求头" />
        </a-form-item>
      </template>
      <a-form-item v-if="grants" label="可用范围">
        <a-radio-group v-model:value="form.all_users" option-type="button">
          <a-radio-button :value="true">所有用户</a-radio-button>
          <a-radio-button :value="false">指定用户</a-radio-button>
        </a-radio-group>
        <a-select v-if="!form.all_users" v-model:value="form.users" mode="multiple" :options="userOptions" placeholder="选择用户" style="width: 100%; margin-top: 10px" />
      </a-form-item>
      <div class="switches">
        <label class="sw"><a-switch v-model:checked="form.enabled" size="small" /> 启用</label>
        <label class="sw">
          <a-switch v-model:checked="form.trusted" size="small" /> 信任
          <InfoTip text="信任的 MCP 工具调用不再按「危险操作需确认」弹确认。只信任你了解的服务。" />
        </label>
      </div>
    </a-form>
    <template #footer>
      <div class="foot">
        <a-button @click="emit('update:open', false)">取消</a-button>
        <a-button type="primary" :loading="busy" :disabled="!canSave" @click="submit">{{ editing ? '保存' : '添加' }}</a-button>
      </div>
    </template>
  </a-drawer>
</template>

<style scoped>
.mono :deep(input),
.mono:deep(textarea),
.mono {
  font-family: var(--lm-mono);
}
.switches {
  display: flex;
  gap: 24px;
}
.sw {
  display: inline-flex;
  align-items: center;
  gap: 8px;
  cursor: pointer;
}
.foot {
  display: flex;
  justify-content: flex-end;
  gap: 8px;
}
</style>
