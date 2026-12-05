<script setup lang="ts">
import { onMounted, reactive, ref } from 'vue'
import { KeyRound, Play, Plus, RefreshCw, ShieldCheck, Trash2 } from 'lucide-vue-next'
import * as api from '@/api'
import InfoTip from '@/components/InfoTip.vue'
import { confirm, toast } from '@/utils/feedback'
import { ago } from '@/utils/format'

const VOLC_BASE = 'https://ark.cn-beijing.volces.com/api/v3'
const KINDS = [
  { value: 'opencode_go', label: 'OpenCode Go' },
  { value: 'volcengine', label: '火山引擎方舟' },
]

const list = ref<api.Provider[]>([])
const loading = ref(false)

async function load() {
  loading.value = true
  try {
    list.value = await api.providers()
  } catch {
    /* 已统一提示 */
  } finally {
    loading.value = false
  }
}
onMounted(load)

// ---------- 添加供应商 ----------
const add = reactive({ open: false, kind: 'opencode_go', name: '', key: '', base: VOLC_BASE, busy: false })
function openAdd() {
  Object.assign(add, { open: true, kind: 'opencode_go', name: '', key: '', base: VOLC_BASE, busy: false })
}
async function submitAdd() {
  if (!add.name.trim() || !add.key.trim()) return
  add.busy = true
  try {
    const r = await api.addProvider({ kind: add.kind, name: add.name.trim(), api_key: add.key.trim(), base_url: add.kind === 'volcengine' ? add.base.trim() : '' })
    add.open = false
    add.key = ''
    if (r.refresh_error) toast.warning(`已添加，但拉取模型失败：${r.refresh_error}`)
    else toast.success('已添加，在下方启用要用的模型')
    load()
  } catch {
    /* 已统一提示 */
  } finally {
    add.busy = false
  }
}

// ---------- 改名 / 换 Key ----------
const edit = reactive({ open: false, p: null as api.Provider | null, name: '', key: '', base: '', busy: false })
function openEdit(p: api.Provider) {
  Object.assign(edit, { open: true, p, name: p.name, key: '', base: p.base_url || (p.kind === 'volcengine' ? VOLC_BASE : ''), busy: false })
}
async function submitEdit() {
  if (!edit.p || !edit.name.trim()) return
  edit.busy = true
  try {
    await api.updateProvider(edit.p.id, { name: edit.name.trim(), api_key: edit.key.trim(), base_url: edit.p.kind === 'volcengine' ? edit.base.trim() : edit.p.base_url })
    toast.success('已保存')
    edit.open = false
    edit.key = ''
    load()
  } catch {
    /* 已统一提示 */
  } finally {
    edit.busy = false
  }
}

async function removeProvider(p: api.Provider) {
  if (!(await confirm({ title: `删除供应商「${p.name}」？`, content: '它的模型都会从用户的模型列表里消失，用这些模型的会话与定时任务需要换模型。', danger: true, okText: '删除' }))) return
  try {
    await api.deleteProvider(p.id)
    toast.success('已删除')
    load()
  } catch {
    /* 已统一提示 */
  }
}

const refreshing = ref<string | null>(null)
async function refresh(p: api.Provider) {
  refreshing.value = p.id
  try {
    const r = await api.refreshProvider(p.id)
    toast.success(`已刷新，共 ${r.count} 个模型`)
  } catch (e) {
    toast.error(api.errorText(e))
  } finally {
    refreshing.value = null
    load()
  }
}

// ---------- 模型 ----------
async function patchModel(p: api.Provider, m: api.ProviderModel, patch: Partial<api.ProviderModel>) {
  try {
    await api.updateModel(p.id, m.model_id, patch)
    Object.assign(m, patch)
  } catch {
    load()
  }
}

const addModel = reactive({ open: false, p: null as api.Provider | null, model_id: '', name: '', kind: 'chat', vision: false, context: 128000, busy: false })
function openAddModel(p: api.Provider) {
  Object.assign(addModel, { open: true, p, model_id: '', name: '', kind: 'chat', vision: false, context: 128000, busy: false })
}
async function submitAddModel() {
  if (!addModel.p || !addModel.model_id.trim()) return
  addModel.busy = true
  try {
    await api.addModel(addModel.p.id, { model_id: addModel.model_id.trim(), name: addModel.name.trim(), kind: addModel.kind, vision: addModel.vision, context: addModel.context })
    toast.success('已添加')
    addModel.open = false
    load()
  } catch {
    /* 已统一提示 */
  } finally {
    addModel.busy = false
  }
}
async function removeModel(p: api.Provider, m: api.ProviderModel) {
  if (!(await confirm({ title: `删除模型「${m.name || m.model_id}」？`, danger: true, okText: '删除' }))) return
  try {
    await api.deleteModel(p.id, m.model_id)
    load()
  } catch {
    /* 已统一提示 */
  }
}

// ---------- 测试模型 ----------
const testing = ref<string | null>(null)
async function testModel(p: api.Provider, m: api.ProviderModel) {
  testing.value = p.id + '/' + m.model_id
  try {
    const r = await api.testModel(p.id, m.model_id)
    if (r.skipped) toast.info(r.message || '已跳过')
    else if (r.ok) toast.success(`「${m.name || m.model_id}」可用，${((r.latency_ms || 0) / 1000).toFixed(1)} 秒响应`)
    else toast.error(`「${m.name || m.model_id}」不可用：${r.error}`)
  } catch {
    /* 已统一提示 */
  } finally {
    testing.value = null
  }
}

const modelColumns = [
  { title: '启用', key: 'enabled', width: 70 },
  { title: '模型', key: 'model' },
  { title: '类型', key: 'kind', width: 110 },
  { title: '看图', key: 'vision', width: 70 },
  { title: '上下文', key: 'context', width: 140 },
  { title: '', key: 'ops', width: 96, align: 'right' as const },
]
</script>

<template>
  <div class="page">
    <div class="page-head">
      <h1>模型供应商</h1>
      <span class="keynote"><ShieldCheck :size="14" /> Key 只保存在服务器，加密存储</span>
      <div class="spacer" />
      <a-button :loading="loading" @click="load"><RefreshCw :size="14" /><span>刷新</span></a-button>
      <a-button type="primary" @click="openAdd"><Plus :size="15" /><span>添加供应商</span></a-button>
    </div>

    <a-spin :spinning="loading && !list.length">
      <a-empty v-if="!loading && !list.length" description="还没有添加模型供应商" class="empty" />
      <section v-for="p in list" :key="p.id" class="panel">
        <div class="panel-head">
          <span>{{ p.name }}</span>
          <a-tag :bordered="false">{{ p.kind_label }}</a-tag>
          <div class="spacer" />
          <a-button size="small" :loading="refreshing === p.id" @click="refresh(p)"><RefreshCw :size="14" /><span>刷新模型</span></a-button>
          <a-button size="small" @click="openAddModel(p)"><Plus :size="14" /><span>添加模型</span></a-button>
          <a-button size="small" @click="openEdit(p)"><KeyRound :size="14" /><span>改名 / 换 Key</span></a-button>
          <a-button size="small" danger aria-label="删除供应商" @click="removeProvider(p)"><Trash2 :size="14" /></a-button>
        </div>
        <div class="meta">
          <span>Key <code class="mono">{{ p.key_hint }}</code></span>
          <span v-if="p.base_url">接口 <code class="mono">{{ p.base_url }}</code></span>
          <span>模型刷新于 {{ ago(p.refreshed_at) }}</span>
          <span>已启用 {{ p.models.filter((m) => m.enabled).length }} / {{ p.models.length }}</span>
        </div>
        <a-alert v-if="p.refresh_error" type="warning" show-icon :message="p.refresh_error" class="gap" />
        <a-table :columns="modelColumns" :data-source="p.models" row-key="model_id" size="small" :pagination="{ pageSize: 15, hideOnSinglePage: true, size: 'small' }" :scroll="{ x: 640 }">
          <template #bodyCell="{ column, record }">
            <template v-if="column.key === 'enabled'">
              <a-tooltip :title="record.supported ? '' : 'Limon 暂不支持这个模型的接口'">
                <a-switch size="small" :checked="record.enabled" :disabled="!record.supported && !record.enabled" @change="(v: any) => patchModel(p, record as api.ProviderModel, { enabled: !!v })" />
              </a-tooltip>
            </template>
            <template v-else-if="column.key === 'model'">
              <div class="mname">
                <span>{{ record.name || record.model_id }}</span>
                <a-tag v-if="record.manual" :bordered="false" class="tag">手动</a-tag>
                <a-tag v-if="record.reasoning" :bordered="false" class="tag">推理</a-tag>
              </div>
              <div v-if="record.name && record.name !== record.model_id" class="mono muted">{{ record.model_id }}</div>
            </template>
            <template v-else-if="column.key === 'kind'">
              <a-select size="small" :value="record.kind" style="width: 90px" :options="[{ value: 'chat', label: '对话' }, { value: 'image', label: '画图' }]" @change="(v: any) => patchModel(p, record as api.ProviderModel, { kind: v })" />
            </template>
            <template v-else-if="column.key === 'vision'">
              <a-switch size="small" :checked="record.vision" @change="(v: any) => patchModel(p, record as api.ProviderModel, { vision: !!v })" />
            </template>
            <template v-else-if="column.key === 'context'">
              <a-input-number
                size="small"
                :value="record.context"
                :min="1000"
                :max="10000000"
                :step="1000"
                style="width: 120px"
                @blur="(e: FocusEvent) => { const v = Number((e.target as HTMLInputElement).value.replace(/,/g, '')); if (v && v !== record.context) patchModel(p, record as api.ProviderModel, { context: v }) }"
              />
            </template>
            <template v-else-if="column.key === 'ops'">
              <a-tooltip title="发一句话测试能不能用">
                <a-button size="small" type="text" aria-label="测试模型" :loading="testing === p.id + '/' + record.model_id" @click="testModel(p, record as api.ProviderModel)"><Play v-if="testing !== p.id + '/' + record.model_id" :size="14" /></a-button>
              </a-tooltip>
              <a-button v-if="record.manual" size="small" type="text" danger aria-label="删除模型" @click="removeModel(p, record as api.ProviderModel)"><Trash2 :size="14" /></a-button>
            </template>
          </template>
        </a-table>
      </section>
    </a-spin>

    <!-- 添加供应商 -->
    <a-modal v-model:open="add.open" title="添加模型供应商" ok-text="添加" cancel-text="取消" :confirm-loading="add.busy" :ok-button-props="{ disabled: !add.name.trim() || !add.key.trim() }" @ok="submitAdd">
      <a-form layout="vertical">
        <a-form-item label="类型">
          <a-radio-group v-model:value="add.kind" option-type="button" :options="KINDS" @change="() => { if (!add.name || KINDS.some((k) => k.label === add.name)) add.name = KINDS.find((k) => k.value === add.kind)?.label ?? '' }" />
        </a-form-item>
        <a-form-item label="名字">
          <a-input v-model:value="add.name" :maxlength="40" placeholder="例如 OpenCode Go" />
        </a-form-item>
        <a-form-item>
          <template #label>API Key <InfoTip text="Key 只保存在服务器，用主密钥加密存储；后台只显示前后 4 位，不会下发给 worker 与客户端。" /></template>
          <a-input-password v-model:value="add.key" autocomplete="off" class="mono" />
        </a-form-item>
        <a-form-item v-if="add.kind === 'volcengine'">
          <template #label>接口地址 <InfoTip text="方舟通常不提供模型列表，添加后在供应商下手动添加模型 ID（或推理接入点 ID）。" /></template>
          <a-input v-model:value="add.base" class="mono" />
        </a-form-item>
      </a-form>
    </a-modal>

    <!-- 改名 / 换 Key -->
    <a-modal v-model:open="edit.open" :title="`编辑 ${edit.p?.name ?? ''}`" ok-text="保存" cancel-text="取消" :confirm-loading="edit.busy" :ok-button-props="{ disabled: !edit.name.trim() }" @ok="submitEdit">
      <a-form layout="vertical">
        <a-form-item label="名字">
          <a-input v-model:value="edit.name" :maxlength="40" />
        </a-form-item>
        <a-form-item>
          <template #label>新的 API Key <InfoTip text="留空则不更换。" /></template>
          <a-input-password v-model:value="edit.key" autocomplete="off" class="mono" :placeholder="`当前 ${edit.p?.key_hint ?? ''}`" />
        </a-form-item>
        <a-form-item v-if="edit.p?.kind === 'volcengine'" label="接口地址">
          <a-input v-model:value="edit.base" class="mono" />
        </a-form-item>
      </a-form>
    </a-modal>

    <!-- 手动添加模型 -->
    <a-modal v-model:open="addModel.open" :title="`添加模型 · ${addModel.p?.name ?? ''}`" ok-text="添加" cancel-text="取消" :confirm-loading="addModel.busy" :ok-button-props="{ disabled: !addModel.model_id.trim() }" @ok="submitAddModel">
      <a-form layout="vertical">
        <a-form-item>
          <template #label>模型 ID <InfoTip text="火山引擎方舟填模型 ID（如 doubao-seed-1-6-250615）或推理接入点 ID（ep-...）。" /></template>
          <a-input v-model:value="addModel.model_id" class="mono" @press-enter="submitAddModel" />
        </a-form-item>
        <a-form-item label="显示名">
          <a-input v-model:value="addModel.name" placeholder="留空使用模型 ID" />
        </a-form-item>
        <a-form-item label="类型">
          <a-radio-group v-model:value="addModel.kind" option-type="button">
            <a-radio-button value="chat">对话</a-radio-button>
            <a-radio-button value="image">画图</a-radio-button>
          </a-radio-group>
        </a-form-item>
        <div class="inline">
          <a-form-item label="看图"><a-switch v-model:checked="addModel.vision" /></a-form-item>
          <a-form-item label="上下文（token）"><a-input-number v-model:value="addModel.context" :min="1000" :max="10000000" :step="1000" style="width: 160px" /></a-form-item>
        </div>
      </a-form>
    </a-modal>
  </div>
</template>

<style scoped>
.keynote {
  display: inline-flex;
  align-items: center;
  gap: 5px;
  font-size: 12.5px;
  color: var(--lm-text-2);
  background: var(--lm-surface-2);
  border: 1px solid var(--lm-border);
  border-radius: 999px;
  padding: 2px 10px;
}
.meta {
  display: flex;
  flex-wrap: wrap;
  gap: 6px 20px;
  font-size: 12.5px;
  color: var(--lm-text-2);
  margin: -4px 0 12px;
}
.gap {
  margin-bottom: 12px;
}
.mname {
  display: flex;
  align-items: center;
  gap: 6px;
}
.tag {
  margin: 0;
}
.empty {
  padding: 60px 0;
}
.inline {
  display: flex;
  gap: 32px;
}
.panel-head {
  flex-wrap: wrap;
}
</style>
