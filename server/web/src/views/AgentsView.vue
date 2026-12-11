<script setup lang="ts">
import { computed, onMounted, reactive, ref } from 'vue'
import { Check, Plus, RefreshCw, X } from 'lucide-vue-next'
import * as api from '@/api'
import AgentBadge from '@/components/AgentBadge.vue'
import InfoTip from '@/components/InfoTip.vue'
import { AGENT_COLORS, AGENT_ICON_NAMES, AGENT_ICONS } from '@/utils/agent'
import { confirm, toast } from '@/utils/feedback'
import { bytes, dateTime, PERMISSIONS, permissionLabel } from '@/utils/format'
import { stripMarkdown } from '@/utils/markdown'

const rows = ref<api.AgentDef[]>([])
const users = ref<api.AdminUser[]>([])
const providers = ref<api.Provider[]>([])
const mcps = ref<api.McpServer[]>([])
const skillList = ref<api.Skill[]>([])
const loading = ref(false)

async function load() {
  loading.value = true
  try {
    ;[rows.value, users.value, providers.value, mcps.value, skillList.value] = await Promise.all([api.agents(), api.users(), api.providers(), api.serverMcp(), api.skills()])
  } catch {
    /* 已统一提示 */
  } finally {
    loading.value = false
  }
}
onMounted(load)

const userOptions = computed(() => users.value.map((u) => ({ value: u.id, label: u.username })))
const userName = (id: string) => users.value.find((u) => u.id === id)?.username ?? id.slice(0, 8)
const mcpOptions = computed(() => mcps.value.map((m) => ({ value: m.id, label: m.name })))
const skillOptions = computed(() => skillList.value.map((s) => ({ value: s.id, label: s.title ? `${s.title}（${s.name}）` : s.name })))
const modelKey = (m: api.ModelRef) => `${m.provider_id}::${m.model_id}`
const modelOptions = computed(() =>
  providers.value
    .map((p) => ({
      label: p.name,
      options: p.models.filter((m) => m.enabled && m.kind === 'chat').map((m) => ({ value: modelKey({ provider_id: p.id, model_id: m.model_id }), label: m.name || m.model_id })),
    }))
    .filter((g) => g.options.length),
)
function modelLabel(m: api.ModelRef | null) {
  if (!m) return '用户上次用的'
  const p = providers.value.find((x) => x.id === m.provider_id)
  const mm = p?.models.find((x) => x.model_id === m.model_id)
  return mm ? mm.name || mm.model_id : m.model_id
}

const columns = [
  { title: '智能体', key: 'name' },
  { title: '默认模型', key: 'model', width: 160 },
  { title: '能力', key: 'caps', width: 200 },
  { title: '可用范围', key: 'grants', width: 140 },
  { title: '更新', key: 'updated', width: 150 },
  { title: '', key: 'ops', width: 130, align: 'right' as const, fixed: (window.innerWidth >= 720 ? 'right' : undefined) as 'right' | undefined },
]
const CAPS: { key: keyof api.Capabilities; label: string }[] = [
  { key: 'computer', label: '操作电脑' },
  { key: 'web', label: '联网' },
  { key: 'draw', label: '画图' },
  { key: 'memory', label: '记忆' },
]

// ---------- 编辑 ----------
function blank(): api.AgentInput {
  return {
    name: '',
    icon: 'bot',
    color: 'lemon',
    description: '',
    prompt: '',
    model: null,
    permission: null,
    capabilities: { computer: true, web: true, draw: true, memory: true },
    mcp: null,
    skills: null,
    workers: [],
    greeting: '',
    examples: [],
    all_users: true,
    users: [],
  }
}
const drawer = reactive({ open: false, editing: null as api.AgentDef | null, busy: false })
const form = ref<api.AgentInput>(blank())
const modelSel = ref<string | undefined>(undefined)
const examplesText = ref('')
const monoPrompt = ref(false)

function openCreate() {
  drawer.editing = null
  form.value = blank()
  modelSel.value = undefined
  examplesText.value = ''
  drawer.open = true
}
function openEdit(a: api.AgentDef) {
  drawer.editing = a
  // 表格行是响应式代理，structuredClone 不能直接克隆，先转成普通 JSON
  const { id: _id, scope: _s, created_at: _c, updated_at: _u, ...input } = JSON.parse(JSON.stringify(a)) as api.AgentDef & { editable?: boolean }
  delete input.editable
  form.value = { ...blank(), ...input }
  if (!AGENT_ICONS[form.value.icon]) form.value.icon = 'bot'
  if (!AGENT_COLORS.some((c) => c.value === form.value.color)) form.value.color = 'lemon'
  modelSel.value = a.model ? modelKey(a.model) : undefined
  examplesText.value = (a.examples ?? []).join('\n')
  drawer.open = true
}

const mcpAll = computed({
  get: () => form.value.mcp === null,
  set: (v: boolean) => (form.value.mcp = v ? null : (form.value.mcp ?? [])),
})
const skillsAll = computed({
  get: () => form.value.skills === null,
  set: (v: boolean) => (form.value.skills = v ? null : (form.value.skills ?? [])),
})
const examplesCount = computed(() => examplesText.value.split('\n').filter((s) => s.trim()).length)
const promptKB = computed(() => new Blob([form.value.prompt]).size / 1024)
const canSave = computed(() => form.value.name.trim() && promptKB.value <= 32 && examplesCount.value <= 6)

async function save() {
  if (!canSave.value) return
  const k = modelSel.value
  const body: api.AgentInput = {
    ...form.value,
    name: form.value.name.trim(),
    model: k ? { provider_id: k.split('::')[0], model_id: k.slice(k.indexOf('::') + 2) } : null,
    examples: examplesText.value.split('\n').map((s) => s.trim()).filter(Boolean),
    users: form.value.all_users ? [] : form.value.users,
    workers: [],
  }
  drawer.busy = true
  try {
    if (drawer.editing) await api.updateAgent(drawer.editing.id, body)
    else await api.createAgent(body)
    toast.success(drawer.editing ? '已保存' : '已创建')
    drawer.open = false
    load()
  } catch {
    /* 已统一提示 */
  } finally {
    drawer.busy = false
  }
}

async function remove(a: api.AgentDef) {
  if (!(await confirm({ title: `删除智能体「${a.name}」？`, content: '已有的会话照常可用，之后按默认智能体处理。', danger: true, okText: '删除' }))) return
  try {
    await api.deleteAgent(a.id)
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
      <h1>智能体</h1>
      <InfoTip text="系统智能体由管理员创建，分给所有用户或指定用户；用户新建会话时可以选，只能用不能改。" />
      <div class="spacer" />
      <a-button :loading="loading" @click="load"><RefreshCw :size="14" /><span>刷新</span></a-button>
      <a-button type="primary" @click="openCreate"><Plus :size="15" /><span>新建智能体</span></a-button>
    </div>

    <div class="panel flush">
      <a-table :columns="columns" :data-source="rows" row-key="id" :loading="loading" :pagination="{ pageSize: 20, hideOnSinglePage: true }" :scroll="{ x: 960 }">
        <template #bodyCell="{ column, record }">
          <template v-if="column.key === 'name'">
            <div class="agent">
              <AgentBadge :icon="record.icon" :color="record.color" />
              <div class="min">
                <div class="aname">{{ record.name }}</div>
                <div v-if="record.description" class="muted small ellipsis">{{ stripMarkdown(record.description) }}</div>
              </div>
            </div>
          </template>
          <template v-else-if="column.key === 'model'">
            <span class="secondary">{{ modelLabel(record.model) }}</span>
            <div v-if="record.permission" class="muted small">{{ permissionLabel(record.permission) }}</div>
          </template>
          <template v-else-if="column.key === 'caps'">
            <span v-for="c in CAPS" :key="c.key" class="cap" :class="{ off: !record.capabilities[c.key] }">
              <Check v-if="record.capabilities[c.key]" :size="12" /><X v-else :size="12" />{{ c.label }}
            </span>
          </template>
          <template v-else-if="column.key === 'grants'">
            <span v-if="record.all_users">所有用户</span>
            <a-tooltip v-else :title="record.users.map(userName).join('、') || '无'">
              <span>{{ record.users.length }} 个用户</span>
            </a-tooltip>
          </template>
          <template v-else-if="column.key === 'updated'"><span class="secondary">{{ dateTime(record.updated_at) }}</span></template>
          <template v-else-if="column.key === 'ops'">
            <a-space :size="4">
              <a-button size="small" @click="openEdit(record)">编辑</a-button>
              <a-button size="small" danger @click="remove(record)">删除</a-button>
            </a-space>
          </template>
        </template>
      </a-table>
    </div>

    <a-drawer v-model:open="drawer.open" :title="drawer.editing ? `编辑 ${drawer.editing.name}` : '新建智能体'" :size="620" destroy-on-hidden>
      <a-form layout="vertical">
        <div class="head-row">
          <AgentBadge :icon="form.icon" :color="form.color" :size="44" />
          <a-form-item label="名字" required class="grow">
            <a-input v-model:value="form.name" :maxlength="40" placeholder="例如 翻译助手" />
          </a-form-item>
        </div>
        <a-form-item label="图标">
          <div class="icons">
            <a-tooltip v-for="n in AGENT_ICON_NAMES" :key="n" :title="n" :mouse-enter-delay="0.4">
              <button type="button" class="icon-opt" :class="{ on: form.icon === n }" :aria-label="n" @click="form.icon = n">
                <component :is="AGENT_ICONS[n]" :size="17" :stroke-width="1.8" />
              </button>
            </a-tooltip>
          </div>
        </a-form-item>
        <a-form-item label="颜色">
          <div class="colors">
            <a-tooltip v-for="c in AGENT_COLORS" :key="c.value" :title="c.label">
              <button type="button" class="color-opt" :class="{ on: form.color === c.value }" :style="{ background: c.hex }" :aria-label="c.label" @click="form.color = c.value" />
            </a-tooltip>
          </div>
        </a-form-item>
        <a-form-item label="简介">
          <a-input v-model:value="form.description" :maxlength="200" />
        </a-form-item>
        <a-form-item :validate-status="promptKB > 32 ? 'error' : undefined" :help="promptKB > 32 ? '提示词最长 32 KB' : undefined">
          <template #label>
            提示词
            <span class="muted small kb">{{ bytes(Math.round(promptKB * 1024)) }} / 32 KB</span>
            <a-checkbox v-model:checked="monoPrompt" class="mono-toggle">等宽</a-checkbox>
          </template>
          <a-textarea v-model:value="form.prompt" :auto-size="{ minRows: 6, maxRows: 18 }" :class="{ mono: monoPrompt }" placeholder="这个智能体的角色、要求与输出格式" />
        </a-form-item>
        <div class="two">
          <a-form-item label="默认模型">
            <a-select v-model:value="modelSel" :options="modelOptions" allow-clear placeholder="用户上次用的" />
          </a-form-item>
          <a-form-item label="默认档位">
            <a-select v-model:value="form.permission" :options="PERMISSIONS" allow-clear placeholder="用户的默认档位" />
          </a-form-item>
        </div>
        <a-form-item label="能力">
          <div class="caps-edit">
            <label v-for="c in CAPS" :key="c.key" class="sw"><a-switch v-model:checked="form.capabilities[c.key]" size="small" /> {{ c.label }}</label>
          </div>
        </a-form-item>
        <a-form-item>
          <template #label>MCP <InfoTip text="「全部」表示用户能用的服务器 MCP 都可以。worker 上的 MCP 跟着「操作电脑」开关。" /></template>
          <a-radio-group v-model:value="mcpAll" option-type="button">
            <a-radio-button :value="true">全部</a-radio-button>
            <a-radio-button :value="false">指定</a-radio-button>
          </a-radio-group>
          <a-select v-if="!mcpAll" v-model:value="form.mcp" mode="multiple" :options="mcpOptions" placeholder="选择服务器 MCP" class="below" not-found-content="还没有服务器 MCP" />
        </a-form-item>
        <a-form-item>
          <template #label>Skills <InfoTip text="「全部」表示用户启用的 Skills 都可以。" /></template>
          <a-radio-group v-model:value="skillsAll" option-type="button">
            <a-radio-button :value="true">全部</a-radio-button>
            <a-radio-button :value="false">指定</a-radio-button>
          </a-radio-group>
          <a-select v-if="!skillsAll" v-model:value="form.skills" mode="multiple" :options="skillOptions" placeholder="选择系统 Skills" class="below" not-found-content="还没有系统 Skills" />
        </a-form-item>
        <a-form-item label="开场白">
          <a-textarea v-model:value="form.greeting" :auto-size="{ minRows: 2, maxRows: 6 }" :maxlength="1000" />
        </a-form-item>
        <a-form-item :validate-status="examplesCount > 6 ? 'error' : undefined" :help="examplesCount > 6 ? '最多 6 条' : undefined">
          <template #label>示例问题 <InfoTip text="每行一条，最多 6 条，显示在新会话的空白页上。" /></template>
          <a-textarea v-model:value="examplesText" :auto-size="{ minRows: 2, maxRows: 6 }" />
        </a-form-item>
        <a-form-item label="可用范围">
          <a-radio-group v-model:value="form.all_users" option-type="button">
            <a-radio-button :value="true">所有用户</a-radio-button>
            <a-radio-button :value="false">指定用户</a-radio-button>
          </a-radio-group>
          <a-select v-if="!form.all_users" v-model:value="form.users" mode="multiple" :options="userOptions" placeholder="选择用户" class="below" />
        </a-form-item>
      </a-form>
      <template #footer>
        <div class="foot">
          <a-button @click="drawer.open = false">取消</a-button>
          <a-button type="primary" :loading="drawer.busy" :disabled="!canSave" @click="save">{{ drawer.editing ? '保存' : '创建' }}</a-button>
        </div>
      </template>
    </a-drawer>
  </div>
</template>

<style scoped>
.agent {
  display: flex;
  align-items: center;
  gap: 10px;
  min-width: 0;
}
.min {
  min-width: 0;
}
.aname {
  font-weight: 550;
}
.small {
  font-size: 12px;
}
.ellipsis {
  max-width: 320px;
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
}
.cap {
  display: inline-flex;
  align-items: center;
  gap: 2px;
  font-size: 12px;
  margin-right: 8px;
  color: var(--lm-text-2);
}
.cap.off {
  color: var(--lm-text-3);
  text-decoration: line-through;
}
.head-row {
  display: flex;
  align-items: flex-end;
  gap: 14px;
}
.head-row .grow {
  flex: 1;
}
.head-row :deep(.badge) {
  margin-bottom: 24px;
}
.icons {
  display: grid;
  grid-template-columns: repeat(auto-fill, 34px);
  gap: 6px;
}
.icon-opt {
  width: 34px;
  height: 34px;
  display: inline-flex;
  align-items: center;
  justify-content: center;
  border: 1px solid var(--lm-border);
  border-radius: 8px;
  background: transparent;
  color: var(--lm-text-2);
  cursor: pointer;
}
.icon-opt:hover {
  background: var(--lm-hover);
  color: var(--lm-text);
}
.icon-opt.on {
  border-color: var(--lm-accent);
  background: var(--lm-accent-bg);
  color: var(--lm-text);
}
.colors {
  display: flex;
  flex-wrap: wrap;
  gap: 10px;
}
.color-opt {
  width: 26px;
  height: 26px;
  border-radius: 50%;
  border: 2px solid transparent;
  cursor: pointer;
  box-shadow: 0 0 0 1px var(--lm-border);
}
.color-opt.on {
  border-color: var(--lm-surface);
  box-shadow: 0 0 0 2px var(--lm-text);
}
.kb {
  margin-left: 8px;
  font-weight: 400;
}
.mono-toggle {
  margin-left: 12px;
  font-weight: 400;
}
.mono {
  font-family: var(--lm-mono);
  font-size: 12.5px;
}
.two {
  display: grid;
  grid-template-columns: 1fr 1fr;
  gap: 12px;
}
.caps-edit {
  display: flex;
  flex-wrap: wrap;
  gap: 20px;
}
.sw {
  display: inline-flex;
  align-items: center;
  gap: 8px;
  cursor: pointer;
}
.below {
  width: 100%;
  margin-top: 10px;
}
.foot {
  display: flex;
  justify-content: flex-end;
  gap: 8px;
}
</style>
