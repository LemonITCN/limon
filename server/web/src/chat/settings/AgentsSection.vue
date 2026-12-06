<script setup lang="ts">
import { computed, onMounted, reactive, ref } from 'vue'
import { useRouter } from 'vue-router'
import { MessageSquarePlus, Plus } from 'lucide-vue-next'
import AgentBadge from '@/components/AgentBadge.vue'
import InfoTip from '@/components/InfoTip.vue'
import Mascot from '../components/Mascot.vue'
import * as api from '../api'
import { chat, reloadAgents, reloadSkills } from '../store'
import { ui } from '../ui'
import { AGENT_COLORS, AGENT_ICON_NAMES, AGENT_ICONS } from '@/utils/agent'
import { confirm, toast } from '@/utils/feedback'
import { PERMISSIONS } from '@/utils/format'

// 智能体（docs/ui.md 6.3）：系统的只读，我的可编辑；每项可以开新会话
const router = useRouter()
const mcps = ref<api.McpServer[]>([])
onMounted(async () => {
  reloadAgents()
  reloadSkills()
  mcps.value = await api.myMcp().catch(() => [])
})

const system = computed(() => chat.agents.filter((a) => !a.editable))
const mine = computed(() => chat.agents.filter((a) => a.editable))

function newChat(id: string | null) {
  router.push(id ? { path: '/', query: { agent: id } } : '/')
}

const CAPS: { key: keyof api.Capabilities; label: string }[] = [
  { key: 'computer', label: '操作电脑' },
  { key: 'web', label: '联网' },
  { key: 'draw', label: '画图' },
  { key: 'memory', label: '记忆' },
]

function blank(): api.AgentInput {
  return { name: '', icon: 'bot', color: 'lemon', description: '', prompt: '', model: null, permission: null, capabilities: { computer: true, web: true, draw: true, memory: true }, mcp: null, skills: null, workers: [], greeting: '', examples: [] }
}
const ed = reactive({ open: false, editing: null as api.AgentDef | null, busy: false, mono: false })
const form = ref<api.AgentInput>(blank())
const modelSel = ref<string | undefined>()
const examplesText = ref('')
const modelKey = (m: api.ModelRef) => `${m.provider_id}::${m.model_id}`

function openCreate() {
  ed.editing = null
  form.value = blank()
  modelSel.value = undefined
  examplesText.value = ''
  ed.open = true
}
function openEdit(a: api.AgentDef) {
  ed.editing = a
  const c = JSON.parse(JSON.stringify(a)) as api.AgentDef
  form.value = { ...blank(), name: c.name, icon: AGENT_ICONS[c.icon] ? c.icon : 'bot', color: AGENT_COLORS.some((x) => x.value === c.color) ? c.color : 'lemon', description: c.description, prompt: c.prompt, model: c.model, permission: c.permission, capabilities: c.capabilities, mcp: c.mcp, skills: c.skills, workers: c.workers ?? [], greeting: c.greeting, examples: c.examples ?? [] }
  modelSel.value = c.model ? modelKey(c.model) : undefined
  examplesText.value = (c.examples ?? []).join('\n')
  ed.open = true
}

const modelOptions = computed(() => {
  const map = new Map<string, { label: string; options: { value: string; label: string }[] }>()
  for (const m of chat.models.filter((x) => x.kind !== 'image')) {
    const g = map.get(m.provider_id) ?? { label: m.provider_name, options: [] }
    g.options.push({ value: modelKey(m), label: m.name || m.model_id })
    map.set(m.provider_id, g)
  }
  return [...map.values()]
})
const mcpOptions = computed(() => mcps.value.map((m) => ({ value: m.id, label: m.name })))
const skillOptions = computed(() => chat.skills.map((s) => ({ value: s.id, label: s.title ? `${s.title}（${s.name}）` : s.name })))
const workerOptions = computed(() => chat.workers.map((w) => ({ value: w.id, label: w.name })))
const mcpAll = computed({ get: () => form.value.mcp === null, set: (v: boolean) => (form.value.mcp = v ? null : (form.value.mcp ?? [])) })
const skillsAll = computed({ get: () => form.value.skills === null, set: (v: boolean) => (form.value.skills = v ? null : (form.value.skills ?? [])) })
const examplesCount = computed(() => examplesText.value.split('\n').filter((s) => s.trim()).length)
const promptKB = computed(() => new Blob([form.value.prompt]).size / 1024)
const canSave = computed(() => !!form.value.name.trim() && promptKB.value <= 32 && examplesCount.value <= 6)

async function save() {
  if (!canSave.value) return
  const k = modelSel.value
  const body: api.AgentInput = {
    ...form.value,
    name: form.value.name.trim(),
    model: k ? { provider_id: k.slice(0, k.indexOf('::')), model_id: k.slice(k.indexOf('::') + 2) } : null,
    examples: examplesText.value.split('\n').map((s) => s.trim()).filter(Boolean),
  }
  ed.busy = true
  try {
    if (ed.editing) await api.updateAgent(ed.editing.id, body)
    else await api.createAgent(body)
    toast.success(ed.editing ? '已保存' : '已创建')
    ed.open = false
    reloadAgents()
  } catch {
    /* 已统一提示 */
  } finally {
    ed.busy = false
  }
}

async function remove() {
  const a = ed.editing
  if (!a) return
  if (!(await confirm({ title: `删除智能体「${a.name}」？`, content: '已有的会话照常可用，之后按默认智能体处理。', okText: '删除', danger: true }))) return
  try {
    await api.deleteAgent(a.id)
    toast.success('已删除')
    ed.open = false
    reloadAgents()
  } catch {
    /* 已统一提示 */
  }
}
</script>

<template>
  <div>
    <h2 class="ch-h2">
      智能体
      <InfoTip text="智能体是一份定义：提示词、默认模型、能力开关等。新会话时选一个，就开它的一个会话；同一个智能体可以开任意多个会话。" />
      <span class="sp" />
      <a-button type="primary" @click="openCreate"><Plus :size="15" /><span>新建</span></a-button>
    </h2>

    <div class="ch-card">
      <div class="ch-row">
        <Mascot :size="32" />
        <div class="lbl">Limon<div class="sub">默认智能体，全部能力打开</div></div>
        <a-tooltip title="开新会话"><a-button type="text" aria-label="开新会话" @click="newChat(null)"><MessageSquarePlus :size="16" /></a-button></a-tooltip>
      </div>
      <div v-for="a in system" :key="a.id" class="ch-row">
        <AgentBadge :icon="a.icon" :color="a.color" :size="32" />
        <div class="lbl">{{ a.name }} <span class="sys">系统</span><div class="sub ell">{{ a.description }}</div></div>
        <a-tooltip title="开新会话"><a-button type="text" aria-label="开新会话" @click="newChat(a.id)"><MessageSquarePlus :size="16" /></a-button></a-tooltip>
      </div>
    </div>

    <div class="ch-card-title">我的</div>
    <div class="ch-card">
      <div v-if="!mine.length" class="ch-row"><span class="secondary">还没有自己的智能体</span></div>
      <div v-for="a in mine" :key="a.id" class="ch-row click" @click="openEdit(a)">
        <AgentBadge :icon="a.icon" :color="a.color" :size="32" />
        <div class="lbl">{{ a.name }}<div class="sub ell">{{ a.description }}</div></div>
        <a-tooltip title="开新会话"><a-button type="text" aria-label="开新会话" @click.stop="newChat(a.id)"><MessageSquarePlus :size="16" /></a-button></a-tooltip>
      </div>
    </div>

    <a-drawer v-model:open="ed.open" :title="ed.editing ? '编辑智能体' : '新建智能体'" :size="ui.compact ? '100%' : 600" destroy-on-hidden>
      <a-form layout="vertical">
        <div class="head-row">
          <AgentBadge :icon="form.icon" :color="form.color" :size="44" />
          <a-form-item label="名字" required class="grow">
            <a-input v-model:value="form.name" :maxlength="40" placeholder="例如 翻译官" />
          </a-form-item>
        </div>
        <a-form-item label="图标">
          <div class="icons">
            <button v-for="n in AGENT_ICON_NAMES" :key="n" type="button" class="icon-opt" :class="{ on: form.icon === n }" :aria-label="n" :title="n" @click="form.icon = n">
              <component :is="AGENT_ICONS[n]" :size="17" :stroke-width="1.8" />
            </button>
          </div>
        </a-form-item>
        <a-form-item label="颜色">
          <div class="colors">
            <button v-for="c in AGENT_COLORS" :key="c.value" type="button" class="color-opt" :class="{ on: form.color === c.value }" :style="{ background: c.hex }" :aria-label="c.label" :title="c.label" @click="form.color = c.value" />
          </div>
        </a-form-item>
        <a-form-item label="简介"><a-input v-model:value="form.description" :maxlength="200" /></a-form-item>
        <a-form-item :validate-status="promptKB > 32 ? 'error' : undefined" :help="promptKB > 32 ? '提示词最长 32 KB' : undefined">
          <template #label>
            提示词
            <span class="kb">{{ promptKB.toFixed(1) }} / 32 KB</span>
            <a-checkbox v-model:checked="ed.mono" class="mono-toggle">等宽</a-checkbox>
          </template>
          <a-textarea v-model:value="form.prompt" :auto-size="{ minRows: 6, maxRows: 18 }" :class="{ mono: ed.mono }" placeholder="这个智能体的角色、要求与输出格式" />
        </a-form-item>
        <div class="two">
          <a-form-item label="默认模型"><a-select v-model:value="modelSel" :options="modelOptions" allow-clear placeholder="上次用的" /></a-form-item>
          <a-form-item label="默认档位"><a-select v-model:value="form.permission" :options="PERMISSIONS" allow-clear placeholder="上次用的" /></a-form-item>
        </div>
        <a-form-item label="能力">
          <div class="caps">
            <label v-for="c in CAPS" :key="c.key" class="sw"><a-switch v-model:checked="form.capabilities[c.key]" size="small" />{{ c.label }}</label>
          </div>
        </a-form-item>
        <a-form-item v-if="form.capabilities.computer">
          <template #label>默认引用的 Worker</template>
          <a-select v-model:value="form.workers" mode="multiple" :options="workerOptions" placeholder="上次用的" />
        </a-form-item>
        <a-form-item>
          <template #label>MCP <InfoTip text="「全部」表示我能用的服务器 MCP 都可以。Worker 上的 MCP 跟着「操作电脑」开关。" /></template>
          <a-radio-group v-model:value="mcpAll" option-type="button">
            <a-radio-button :value="true">全部</a-radio-button>
            <a-radio-button :value="false">指定</a-radio-button>
          </a-radio-group>
          <a-select v-if="!mcpAll" v-model:value="form.mcp" mode="multiple" :options="mcpOptions" class="below" placeholder="选择 MCP" not-found-content="没有可用的 MCP" />
        </a-form-item>
        <a-form-item>
          <template #label>Skills <InfoTip text="「全部」表示我启用的 Skills 都可以。" /></template>
          <a-radio-group v-model:value="skillsAll" option-type="button">
            <a-radio-button :value="true">全部</a-radio-button>
            <a-radio-button :value="false">指定</a-radio-button>
          </a-radio-group>
          <a-select v-if="!skillsAll" v-model:value="form.skills" mode="multiple" :options="skillOptions" class="below" placeholder="选择 Skills" not-found-content="没有 Skills" />
        </a-form-item>
        <a-form-item label="开场白"><a-textarea v-model:value="form.greeting" :auto-size="{ minRows: 2, maxRows: 6 }" :maxlength="1000" /></a-form-item>
        <a-form-item :validate-status="examplesCount > 6 ? 'error' : undefined" :help="examplesCount > 6 ? '最多 6 条' : undefined">
          <template #label>示例问题 <InfoTip text="每行一条，最多 6 条，显示在新会话的空白页上。" /></template>
          <a-textarea v-model:value="examplesText" :auto-size="{ minRows: 2, maxRows: 6 }" />
        </a-form-item>
      </a-form>
      <template #footer>
        <div class="foot">
          <a-button v-if="ed.editing" danger @click="remove">删除</a-button>
          <span class="sp" />
          <a-button @click="ed.open = false">取消</a-button>
          <a-button type="primary" :loading="ed.busy" :disabled="!canSave" @click="save">{{ ed.editing ? '保存' : '创建' }}</a-button>
        </div>
      </template>
    </a-drawer>
  </div>
</template>

<style scoped>
.sp {
  flex: 1;
}
.sys {
  font-size: 10.5px;
  padding: 0 5px;
  border-radius: 4px;
  background: var(--lm-neutral-bg);
  color: var(--lm-text-2);
  line-height: 16px;
  font-weight: 500;
  margin-left: 4px;
}
.ell {
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
}
.click {
  cursor: pointer;
}
.click:hover {
  background: var(--ch-hover);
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
  background: var(--ch-hover);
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
  font-size: 12px;
  color: var(--lm-text-3);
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
.caps {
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
  align-items: center;
  gap: 8px;
}
@media (max-width: 600px) {
  .two {
    grid-template-columns: 1fr;
    gap: 0;
  }
}
</style>
