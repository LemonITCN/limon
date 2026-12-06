<script setup lang="ts">
import { computed, onMounted, reactive, ref, watch } from 'vue'
import { Pin, Plus, Search } from 'lucide-vue-next'
import InfoTip from '@/components/InfoTip.vue'
import * as api from '../api'
import { agentOf, chat, reloadAgents } from '../store'
import { timeLabel } from '../util'
import { confirm, toast } from '@/utils/feedback'

// 记忆（docs/ui.md 6.3、docs/platform.md 4）
const TYPES: { value: api.MemoryType; label: string }[] = [
  { value: 'user', label: '关于我' },
  { value: 'feedback', label: '做法与纠正' },
  { value: 'project', label: '进行中的事' },
  { value: 'reference', label: '资料位置' },
]
const SOURCES: Record<string, string> = { user: '你让它记的', model: '模型记的', background: '后台整理', manual: '手动添加' }
const typeLabel = (t: string) => TYPES.find((x) => x.value === t)?.label ?? t

const settings = reactive({ auto: true, background: true, server_enabled: true, server_background: true, loaded: false })
const list = ref<api.Memory[]>([])
const loading = ref(false)
const filter = reactive({ q: '', type: '' as string, agent: '' as string })

async function load() {
  loading.value = true
  try {
    list.value = await api.memories({ q: filter.q.trim() || undefined, type: filter.type || undefined, agent_id: filter.agent || undefined })
  } catch {
    /* 已统一提示 */
  } finally {
    loading.value = false
  }
}
let timer: number | undefined
watch(
  () => [filter.q, filter.type, filter.agent],
  () => {
    clearTimeout(timer)
    timer = window.setTimeout(load, 250)
  },
)
onMounted(async () => {
  reloadAgents()
  load()
  try {
    Object.assign(settings, await api.memorySettings(), { loaded: true })
  } catch {
    /* 已统一提示 */
  }
})

async function putSettings() {
  try {
    await api.putMemorySettings({ auto: settings.auto, background: settings.background })
  } catch {
    /* 已统一提示 */
  }
}

const agentOptions = computed(() => [{ value: '', label: '全部归属' }, { value: 'shared', label: '共享' }, ...chat.agents.map((a) => ({ value: a.id, label: a.name }))])
const ownerOptions = computed(() => [{ value: '', label: '共享（所有智能体）' }, ...chat.agents.map((a) => ({ value: a.id, label: a.name + ' 专用' }))])
const typeOptions = computed(() => [{ value: '', label: '全部类型' }, ...TYPES])

// ---------- 编辑 ----------
const ed = reactive({ open: false, editing: null as api.Memory | null, busy: false })
const form = reactive({ type: 'user' as api.MemoryType, title: '', content: '', agent_id: '', pinned: false })
function openCreate() {
  ed.editing = null
  Object.assign(form, { type: 'user', title: '', content: '', agent_id: '', pinned: false })
  ed.open = true
}
function openEdit(m: api.Memory) {
  ed.editing = m
  Object.assign(form, { type: m.type, title: m.title, content: m.content, agent_id: m.agent_id ?? '', pinned: m.pinned })
  ed.open = true
}
async function save() {
  if (!form.title.trim()) return
  ed.busy = true
  try {
    if (ed.editing) await api.updateMemory(ed.editing.id, { type: form.type, title: form.title.trim(), content: form.content, pinned: form.pinned, agent_id: form.agent_id })
    else await api.createMemory({ type: form.type, title: form.title.trim(), content: form.content, pinned: form.pinned, agent_id: form.agent_id || null })
    toast.success(ed.editing ? '已保存' : '已添加')
    ed.open = false
    load()
  } catch {
    /* 已统一提示 */
  } finally {
    ed.busy = false
  }
}
async function togglePin(m: api.Memory) {
  try {
    await api.updateMemory(m.id, { pinned: !m.pinned })
    load()
  } catch {
    /* 已统一提示 */
  }
}
async function remove() {
  const m = ed.editing
  if (!m) return
  if (!(await confirm({ title: `删除记忆「${m.title}」？`, okText: '删除', danger: true }))) return
  try {
    await api.deleteMemory(m.id)
    ed.open = false
    load()
  } catch {
    /* 已统一提示 */
  }
}
async function clearAll() {
  if (!(await confirm({ title: '清空全部记忆？', content: '所有记忆都会删除，不能恢复。', okText: '清空', danger: true }))) return
  if (!(await confirm({ title: '再确认一次：清空全部记忆？', okText: '确定清空', danger: true }))) return
  try {
    await api.clearMemories()
    toast.success('已清空')
    load()
  } catch {
    /* 已统一提示 */
  }
}
</script>

<template>
  <div>
    <h2 class="ch-h2">
      记忆
      <InfoTip text="Limon 会记住关于你的长期有效的信息（身份、偏好、纠正过的做法、进行中的事），以后的对话里用得上。可以在会话设置里对单个会话关掉，或开无痕会话。" />
      <span class="sp" />
      <a-button type="primary" @click="openCreate"><Plus :size="15" /><span>新增</span></a-button>
    </h2>

    <div class="ch-card">
      <div class="ch-row">
        <div class="lbl">对话中自动记忆<div class="sub">模型在对话里主动记下长期有用的信息</div></div>
        <a-switch v-model:checked="settings.auto" :disabled="!settings.server_enabled" @change="putSettings" />
      </div>
      <div class="ch-row">
        <div class="lbl">
          后台整理
          <div class="sub">{{ settings.server_background ? '会话闲置后自动整理出值得记住的内容' : '管理员关闭了后台整理' }}</div>
        </div>
        <a-switch v-model:checked="settings.background" :disabled="!settings.server_enabled || !settings.server_background" @change="putSettings" />
      </div>
      <div v-if="settings.loaded && !settings.server_enabled" class="ch-row"><span class="secondary">管理员关闭了记忆功能</span></div>
    </div>

    <div class="filters">
      <a-input v-model:value="filter.q" placeholder="搜索" allow-clear class="q">
        <template #prefix><Search :size="14" class="mi" /></template>
      </a-input>
      <a-select v-model:value="filter.type" :options="typeOptions" class="fs" />
      <a-select v-model:value="filter.agent" :options="agentOptions" class="fs" />
    </div>

    <div class="ch-card">
      <div v-if="loading && !list.length" class="ch-row"><a-spin size="small" /></div>
      <div v-else-if="!list.length" class="ch-row"><span class="secondary">没有记忆</span></div>
      <div v-for="m in list" :key="m.id" class="mem" role="button" tabindex="0" @click="openEdit(m)" @keydown.enter="openEdit(m)">
        <div class="mh">
          <span class="tag" :class="m.type">{{ typeLabel(m.type) }}</span>
          <span class="mt">{{ m.title }}</span>
          <a-tooltip :title="m.pinned ? '取消置顶' : '置顶'">
            <button type="button" class="pin" :class="{ on: m.pinned }" :aria-label="m.pinned ? '取消置顶' : '置顶'" @click.stop="togglePin(m)"><Pin :size="14" /></button>
          </a-tooltip>
        </div>
        <div v-if="m.content" class="mc">{{ m.content }}</div>
        <div class="mf">
          {{ SOURCES[m.source] ?? m.source }} · {{ m.agent_id ? (agentOf(m.agent_id)?.name ?? '已删除的智能体') + ' 专用' : '共享' }} · 更新于 {{ timeLabel(m.updated_at) }}
        </div>
      </div>
    </div>

    <div class="danger-zone">
      <a-button danger @click="clearAll">清空全部记忆</a-button>
    </div>

    <a-modal v-model:open="ed.open" :title="ed.editing ? '编辑记忆' : '新增记忆'" :width="520" :footer="null" destroy-on-hidden>
      <a-form layout="vertical">
        <div class="two">
          <a-form-item label="类型"><a-select v-model:value="form.type" :options="TYPES" /></a-form-item>
          <a-form-item label="归属"><a-select v-model:value="form.agent_id" :options="ownerOptions" /></a-form-item>
        </div>
        <a-form-item label="标题" required><a-input v-model:value="form.title" :maxlength="120" placeholder="一行摘要" /></a-form-item>
        <a-form-item label="正文"><a-textarea v-model:value="form.content" :auto-size="{ minRows: 4, maxRows: 12 }" :maxlength="4096" /></a-form-item>
        <a-checkbox v-model:checked="form.pinned">置顶</a-checkbox>
        <div class="foot">
          <a-button v-if="ed.editing" danger @click="remove">删除</a-button>
          <span class="sp" />
          <a-button @click="ed.open = false">取消</a-button>
          <a-button type="primary" :loading="ed.busy" :disabled="!form.title.trim()" @click="save">保存</a-button>
        </div>
      </a-form>
    </a-modal>
  </div>
</template>

<style scoped>
.sp {
  flex: 1;
}
.filters {
  display: flex;
  flex-wrap: wrap;
  gap: 8px;
  margin: 20px 0 10px;
}
.q {
  flex: 1;
  min-width: 180px;
}
.fs {
  width: 150px;
}
.mi {
  color: var(--lm-text-3);
}
.mem {
  padding: 12px 16px;
  cursor: pointer;
  outline: none;
}
.mem + .mem {
  border-top: 1px solid var(--lm-border);
}
.mem:hover,
.mem:focus-visible {
  background: var(--ch-hover);
}
.mh {
  display: flex;
  align-items: center;
  gap: 8px;
}
.tag {
  flex: none;
  font-size: 11px;
  padding: 0 6px;
  border-radius: 5px;
  line-height: 18px;
  background: var(--lm-neutral-bg);
  color: var(--lm-text-2);
}
.tag.user {
  background: rgba(42, 98, 214, 0.12);
  color: #2a62d6;
}
.tag.feedback {
  background: var(--lm-accent-bg);
  color: var(--lm-accent-text);
}
.tag.project {
  background: var(--lm-success-bg);
  color: var(--lm-success);
}
.mt {
  flex: 1;
  min-width: 0;
  font-weight: 600;
  font-size: 14px;
}
.pin {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  width: 26px;
  height: 26px;
  border: 0;
  border-radius: 6px;
  background: transparent;
  color: var(--lm-text-3);
  cursor: pointer;
}
.pin:hover {
  background: var(--ch-active);
}
.pin.on {
  color: var(--lm-accent-text);
}
.mc {
  margin-top: 4px;
  font-size: 13px;
  color: var(--lm-text-2);
  display: -webkit-box;
  -webkit-line-clamp: 2;
  -webkit-box-orient: vertical;
  overflow: hidden;
  white-space: pre-line;
}
.mf {
  margin-top: 6px;
  font-size: 12px;
  color: var(--lm-text-3);
}
.danger-zone {
  margin-top: 8px;
}
.two {
  display: grid;
  grid-template-columns: 1fr 1fr;
  gap: 12px;
}
.foot {
  display: flex;
  align-items: center;
  gap: 8px;
  margin-top: 18px;
}
</style>
