<script setup lang="ts">
import { computed, onMounted, reactive, ref } from 'vue'
import { ChevronDown, Pencil, Plus, RefreshCw, Trash2 } from 'lucide-vue-next'
import * as api from '@/api'
import InfoTip from '@/components/InfoTip.vue'
import { confirm, toast } from '@/utils/feedback'
import { dateTime, permissionLabel } from '@/utils/format'
import { renderMarkdown, stripMarkdown } from '@/utils/markdown'

const rows = ref<api.Task[]>([])
const users = ref<api.AdminUser[]>([])
const workers = ref<api.Worker[]>([])
const loading = ref(false)

async function load() {
  loading.value = true
  try {
    ;[rows.value, users.value, workers.value] = await Promise.all([api.tasks(), api.users(), api.workers()])
  } catch {
    /* 已统一提示 */
  } finally {
    loading.value = false
  }
}
onMounted(load)

const userName = (id: string) => users.value.find((u) => u.id === id)?.username ?? id.slice(0, 8)
const workerName = (id: string) => workers.value.find((w) => w.id === id)?.name ?? id.slice(0, 8)

function scheduleText(s: api.Schedule) {
  if (s.kind === 'cron') return `cron ${s.expr}${s.tz ? `（${s.tz}）` : ''}`
  if (s.kind === 'interval') return s.minutes % 60 === 0 ? `每 ${s.minutes / 60} 小时` : `每 ${s.minutes} 分钟`
  return `一次 ${dateTime(s.at)}`
}

const runLabel: Record<string, [string, string]> = {
  running: ['运行中', 'warn'],
  success: ['成功', 'ok'],
  failed: ['失败', 'bad'],
  skipped: ['跳过', ''],
  cancelled: ['已取消', ''],
}

const columns = [
  { title: '任务', key: 'name', width: 180 },
  { title: '用户', key: 'user', width: 110 },
  { title: '计划', key: 'schedule', width: 200 },
  { title: 'Worker', key: 'workers', width: 160 },
  { title: '下次执行', key: 'next', width: 150 },
  { title: '上次执行', key: 'last', width: 170 },
  { title: '状态', key: 'enabled', width: 80 },
]
const customRow = (r: api.Task) => ({ onClick: () => openDetail(r), style: 'cursor: pointer' })

// ---------------- 详情抽屉 ----------------

const detail = reactive({ open: false, task: null as api.Task | null, notesOpen: false })

async function openDetail(t: api.Task) {
  Object.assign(detail, { open: true, task: t, notesOpen: false })
  Object.assign(data, { table: '', rows: [], total: 0, page: 1, q: '' })
  await refreshTask()
}

async function refreshTask() {
  if (!detail.task) return
  try {
    detail.task = await api.getTask(detail.task.id)
    const tables = detail.task.tables ?? []
    if (!tables.some((t) => t.name === data.table)) data.table = tables[0]?.name ?? ''
    await loadRows()
  } catch {
    /* 已统一提示 */
  }
}

const notesHtml = computed(() => renderMarkdown(detail.task?.notes ?? ''))

// ---------------- 笔记编辑 ----------------

const NOTES_MAX = 20000
const notesEdit = reactive({ open: false, text: '', busy: false })
function editNotes() {
  Object.assign(notesEdit, { open: true, text: detail.task?.notes ?? '', busy: false })
}
async function saveNotes() {
  if (!detail.task || notesEdit.text.length > NOTES_MAX) return
  notesEdit.busy = true
  try {
    await api.putTaskNotes(detail.task.id, notesEdit.text)
    toast.success('笔记已保存')
    notesEdit.open = false
    detail.notesOpen = true
    await refreshTask()
  } catch {
    /* 已统一提示 */
  } finally {
    notesEdit.busy = false
  }
}

// ---------------- 数据存储 ----------------

const PAGE = 50
const data = reactive({ table: '', rows: [] as api.TaskDataRow[], total: 0, page: 1, q: '', loading: false })
const tables = computed(() => detail.task?.tables ?? [])

async function loadRows() {
  if (!detail.task || !data.table) {
    Object.assign(data, { rows: [], total: 0 })
    return
  }
  data.loading = true
  try {
    const r = await api.taskRows(detail.task.id, { table: data.table, q: data.q.trim() || undefined, limit: PAGE, offset: (data.page - 1) * PAGE })
    data.rows = r.rows
    data.total = r.total
  } catch {
    /* 已统一提示 */
  } finally {
    data.loading = false
  }
}
function selectTable(name: string) {
  Object.assign(data, { table: name, page: 1, q: '' })
  loadRows()
}
function search() {
  data.page = 1
  loadRows()
}
function onPage(p: number) {
  data.page = p
  loadRows()
}

const rowColumns = [
  { title: 'key', key: 'key', width: 180 },
  { title: '内容', key: 'data' },
  { title: '更新时间', key: 'updated', width: 150 },
  { title: '', key: 'ops', width: 84, align: 'right' as const },
]
const oneLine = (v: unknown) => JSON.stringify(v)

// 行编辑：新增或编辑一行（内容必须是 JSON 对象）
const rowEdit = reactive({ open: false, creating: false, table: '', key: '', json: '', busy: false })
const jsonError = computed(() => {
  const t = rowEdit.json.trim()
  if (!t) return '请填写内容'
  try {
    const v = JSON.parse(t)
    if (!v || typeof v !== 'object' || Array.isArray(v)) return '内容必须是 JSON 对象（{ ... }）'
  } catch (e) {
    return 'JSON 格式不对：' + (e as Error).message
  }
  return ''
})
const rowBytes = computed(() => new Blob([rowEdit.json]).size)
const canSaveRow = computed(() => rowEdit.table.trim() && rowEdit.key.trim() && !jsonError.value)

function addRow() {
  Object.assign(rowEdit, { open: true, creating: true, table: data.table, key: '', json: '{\n  \n}', busy: false })
}
function editRow(r: api.TaskDataRow) {
  Object.assign(rowEdit, { open: true, creating: false, table: data.table, key: r.key, json: JSON.stringify(r.data, null, 2), busy: false })
}
async function saveRow() {
  if (!detail.task || !canSaveRow.value) return
  const table = rowEdit.table.trim()
  const key = rowEdit.key.trim()
  if (rowEdit.creating && table === data.table && data.rows.some((r) => r.key === key)) {
    if (!(await confirm({ title: `key「${key}」已存在，覆盖这一行？`, okText: '覆盖' }))) return
  }
  rowEdit.busy = true
  try {
    await api.putTaskRows(detail.task.id, table, [{ key, data: JSON.parse(rowEdit.json) }])
    toast.success('已保存')
    rowEdit.open = false
    if (table !== data.table) Object.assign(data, { table, page: 1, q: '' })
    await refreshTask()
  } catch {
    /* 已统一提示 */
  } finally {
    rowEdit.busy = false
  }
}
async function removeRow(r: api.TaskDataRow) {
  if (!detail.task) return
  if (!(await confirm({ title: `删除「${r.key}」这一行？`, danger: true, okText: '删除' }))) return
  try {
    await api.deleteTaskRows(detail.task.id, data.table, [r.key])
    toast.success('已删除')
    await refreshTask()
  } catch {
    /* 已统一提示 */
  }
}
async function dropTable() {
  if (!detail.task || !data.table) return
  const n = tables.value.find((t) => t.name === data.table)?.rows ?? 0
  if (!(await confirm({ title: `删除整张表「${data.table}」？`, content: `表里的 ${n} 行全部删除，不能恢复。`, danger: true, okText: '删除' }))) return
  try {
    await api.dropTaskTable(detail.task.id, data.table)
    toast.success('已删除')
    data.table = ''
    await refreshTask()
  } catch {
    /* 已统一提示 */
  }
}

const rename = reactive({ open: false, to: '', busy: false })
function openRename() {
  Object.assign(rename, { open: true, to: data.table, busy: false })
}
async function saveRename() {
  const to = rename.to.trim()
  if (!detail.task || !to || to === data.table) return
  rename.busy = true
  try {
    await api.renameTaskTable(detail.task.id, data.table, to)
    toast.success('已重命名')
    rename.open = false
    data.table = to
    await refreshTask()
  } catch {
    /* 已统一提示 */
  } finally {
    rename.busy = false
  }
}
</script>

<template>
  <div class="page">
    <div class="page-head">
      <h1>定时任务</h1>
      <InfoTip text="所有用户的定时任务。点一行查看详情，可以编辑任务笔记和数据存储（改动记入审计日志）；任务本身由用户在客户端里创建和管理。" />
      <div class="spacer" />
      <a-button :loading="loading" @click="load"><RefreshCw :size="14" /><span>刷新</span></a-button>
    </div>
    <div class="panel flush">
      <a-table :columns="columns" :data-source="rows" row-key="id" :loading="loading" :pagination="{ pageSize: 20, hideOnSinglePage: true }" :scroll="{ x: 1000 }" :on-row="customRow">
        <template #bodyCell="{ column, record }">
          <template v-if="column.key === 'name'"><span class="tname">{{ record.name }}</span></template>
          <template v-else-if="column.key === 'user'">{{ userName(record.user_id) }}</template>
          <template v-else-if="column.key === 'schedule'"><span class="secondary">{{ scheduleText(record.schedule) }}</span></template>
          <template v-else-if="column.key === 'workers'">
            <span v-if="!record.workers.length" class="muted">—</span>
            <a-tag v-for="w in record.workers" :key="w" :bordered="false">{{ workerName(w) }}</a-tag>
          </template>
          <template v-else-if="column.key === 'next'"><span class="secondary">{{ dateTime(record.next_run_at) }}</span></template>
          <template v-else-if="column.key === 'last'">
            <template v-if="record.last_run">
              <span class="status" :class="runLabel[record.last_run.status]?.[1]">{{ runLabel[record.last_run.status]?.[0] ?? record.last_run.status }}</span>
              <div class="muted small">{{ dateTime(record.last_run.started_at) }}</div>
            </template>
            <span v-else class="muted">—</span>
          </template>
          <template v-else-if="column.key === 'enabled'">
            <span class="status" :class="record.enabled ? 'ok' : ''">{{ record.enabled ? '启用' : '停用' }}</span>
          </template>
        </template>
      </a-table>
    </div>

    <a-drawer v-model:open="detail.open" :title="detail.task?.name || '任务'" :size="860" destroy-on-hidden>
      <template v-if="detail.task">
        <section class="sec">
          <div class="meta">
            <span>{{ userName(detail.task.user_id) }}</span>
            <span>{{ scheduleText(detail.task.schedule) }}</span>
            <span class="mono">{{ detail.task.model.model_id }}</span>
            <span>{{ permissionLabel(detail.task.permission) }}</span>
            <span>错过时{{ detail.task.missed === 'skip' ? '跳过' : '补执行' }}</span>
            <span v-if="detail.task.reuse_session">沿用同一会话</span>
            <span class="status" :class="detail.task.enabled ? 'ok' : ''">{{ detail.task.enabled ? '启用' : '停用' }}</span>
          </div>
          <pre class="code-block">{{ detail.task.prompt }}</pre>
          <div v-if="detail.task.last_run" class="last">
            <span class="status" :class="runLabel[detail.task.last_run.status]?.[1]">{{ runLabel[detail.task.last_run.status]?.[0] ?? detail.task.last_run.status }}</span>
            <span class="muted small">{{ dateTime(detail.task.last_run.started_at) }}</span>
            <div v-if="detail.task.last_run.error" class="err">{{ detail.task.last_run.error }}</div>
            <div v-else-if="detail.task.last_run.summary" class="sum secondary">{{ stripMarkdown(detail.task.last_run.summary) }}</div>
          </div>
        </section>

        <section class="sec">
          <div class="sec-head">
            <button type="button" class="fold" :class="{ open: detail.notesOpen }" @click="detail.notesOpen = !detail.notesOpen">
              <ChevronDown :size="15" class="chev" />
              <span>任务笔记</span>
              <span class="muted small">{{ detail.task.notes ? `${detail.task.notes.length} 字` : '空' }}</span>
            </button>
            <InfoTip text="跨次保存的文字，每次执行时放进系统提示词；AI 执行时也会改写它。最多 2 万字。" />
            <div class="spacer" />
            <a-button size="small" @click="editNotes"><Pencil :size="13" /><span>编辑</span></a-button>
          </div>
          <div class="collapse" :class="{ open: detail.notesOpen }">
            <div class="collapse-inner">
              <div v-if="detail.task.notes" class="notes md" v-html="notesHtml" />
              <div v-else class="muted small notes-empty">还没有笔记</div>
            </div>
          </div>
        </section>

        <section class="sec">
          <div class="sec-head">
            <span class="sec-title">数据存储</span>
            <InfoTip text="任务自己的数据表：每行一个 key（同表内唯一）和一个 JSON 对象，单行不超过 16 KB。一个任务最多 50 张表、共 1 万行。执行时 AI 按表里的行处理，删掉的行以后不再处理。" />
            <div class="spacer" />
            <a-button size="small" type="primary" @click="addRow"><Plus :size="13" /><span>新增行</span></a-button>
          </div>
          <a-empty v-if="!tables.length" description="还没有数据表" />
          <template v-else>
            <div class="tabs">
              <button v-for="t in tables" :key="t.name" type="button" class="tab" :class="{ on: t.name === data.table }" @click="selectTable(t.name)">
                <span>{{ t.name }}</span><span class="cnt">{{ t.rows }}</span>
              </button>
            </div>
            <div class="toolbar">
              <a-input-search v-model:value="data.q" placeholder="按 key 或内容筛选" allow-clear class="q" @search="search" />
              <div class="spacer" />
              <a-button size="small" @click="openRename"><Pencil :size="13" /><span>重命名表</span></a-button>
              <a-button size="small" danger @click="dropTable"><Trash2 :size="13" /><span>删除表</span></a-button>
            </div>
            <a-table
              :columns="rowColumns"
              :data-source="data.rows"
              row-key="key"
              size="small"
              :loading="data.loading"
              :pagination="{ current: data.page, pageSize: PAGE, total: data.total, hideOnSinglePage: true, showSizeChanger: false, onChange: onPage, showTotal: (n: number) => `共 ${n} 行` }"
            >
              <template #bodyCell="{ column, record }">
                <template v-if="column.key === 'key'"><code class="mono">{{ record.key }}</code></template>
                <template v-else-if="column.key === 'data'"><code class="mono json" :title="oneLine(record.data)">{{ oneLine(record.data) }}</code></template>
                <template v-else-if="column.key === 'updated'"><span class="secondary small">{{ dateTime(record.updated_at) }}</span></template>
                <template v-else-if="column.key === 'ops'">
                  <a-space :size="2">
                    <a-tooltip title="编辑"><a-button size="small" type="text" aria-label="编辑" @click="editRow(record as api.TaskDataRow)"><Pencil :size="13" /></a-button></a-tooltip>
                    <a-tooltip title="删除"><a-button size="small" type="text" danger aria-label="删除" @click="removeRow(record as api.TaskDataRow)"><Trash2 :size="13" /></a-button></a-tooltip>
                  </a-space>
                </template>
              </template>
            </a-table>
          </template>
        </section>
      </template>
    </a-drawer>

    <a-modal v-model:open="notesEdit.open" title="编辑任务笔记" :width="760" ok-text="保存" cancel-text="取消" :confirm-loading="notesEdit.busy" :ok-button-props="{ disabled: notesEdit.text.length > NOTES_MAX }" @ok="saveNotes">
      <a-textarea v-model:value="notesEdit.text" class="mono" :auto-size="{ minRows: 14, maxRows: 26 }" />
      <div class="count small" :class="{ over: notesEdit.text.length > NOTES_MAX }">{{ notesEdit.text.length }} / {{ NOTES_MAX }}</div>
    </a-modal>

    <a-modal v-model:open="rowEdit.open" :title="rowEdit.creating ? '新增行' : `编辑「${rowEdit.key}」`" :width="680" ok-text="保存" cancel-text="取消" :confirm-loading="rowEdit.busy" :ok-button-props="{ disabled: !canSaveRow }" @ok="saveRow">
      <a-form layout="vertical">
        <div class="two">
          <a-form-item label="表" required>
            <a-auto-complete v-if="rowEdit.creating" v-model:value="rowEdit.table" :options="tables.map((t) => ({ value: t.name }))" :maxlength="40" placeholder="选择或输入新表名" />
            <a-input v-else :value="rowEdit.table" disabled />
          </a-form-item>
          <a-form-item label="key" required>
            <a-input v-model:value="rowEdit.key" class="mono" :maxlength="200" :disabled="!rowEdit.creating" />
          </a-form-item>
        </div>
        <a-form-item required :validate-status="rowEdit.json && jsonError ? 'error' : undefined" :help="rowEdit.json && jsonError ? jsonError : undefined">
          <template #label>
            <span>内容（JSON 对象）</span>
            <span class="muted small kb">{{ (rowBytes / 1024).toFixed(1) }} / 16 KB</span>
          </template>
          <a-textarea v-model:value="rowEdit.json" class="mono" :auto-size="{ minRows: 10, maxRows: 24 }" spellcheck="false" />
        </a-form-item>
      </a-form>
    </a-modal>

    <a-modal v-model:open="rename.open" title="重命名表" :width="420" ok-text="保存" cancel-text="取消" :confirm-loading="rename.busy" :ok-button-props="{ disabled: !rename.to.trim() || rename.to.trim() === data.table }" @ok="saveRename">
      <a-input v-model:value="rename.to" :maxlength="40" @press-enter="saveRename" />
    </a-modal>
  </div>
</template>

<style scoped>
.tname {
  font-weight: 550;
  white-space: nowrap;
}
.small {
  font-size: 12px;
}
.err {
  color: var(--lm-danger);
  font-size: 13px;
  width: 100%;
}
.sec {
  margin-bottom: 26px;
}
.sec-head {
  display: flex;
  align-items: center;
  gap: 6px;
  margin-bottom: 10px;
}
.sec-head .spacer,
.toolbar .spacer {
  flex: 1;
}
.sec-title {
  font-weight: 600;
  font-size: 14.5px;
}
.meta {
  display: flex;
  flex-wrap: wrap;
  gap: 6px 14px;
  font-size: 13px;
  color: var(--lm-text-2);
  margin-bottom: 10px;
}
.last {
  display: flex;
  flex-wrap: wrap;
  align-items: center;
  gap: 6px 10px;
  margin-top: 10px;
}
.sum {
  width: 100%;
  font-size: 13px;
  white-space: pre-wrap;
  max-height: 120px;
  overflow: auto;
}
.fold {
  display: inline-flex;
  align-items: center;
  gap: 6px;
  border: 0;
  background: transparent;
  padding: 2px 4px 2px 0;
  cursor: pointer;
  color: var(--lm-text);
  font-weight: 600;
  font-size: 14.5px;
}
.fold .chev {
  transform: rotate(-90deg);
  transition: transform 0.2s ease;
  color: var(--lm-text-2);
}
.fold.open .chev {
  transform: rotate(0deg);
}
.fold .muted {
  font-weight: 400;
}
/* 折叠展开：grid 行高过渡 */
.collapse {
  display: grid;
  grid-template-rows: 0fr;
  opacity: 0;
  transition: grid-template-rows 0.22s ease, opacity 0.22s ease;
}
.collapse.open {
  grid-template-rows: 1fr;
  opacity: 1;
}
.collapse-inner {
  min-height: 0;
  overflow: hidden;
}
.notes {
  border: 1px solid var(--lm-border);
  border-radius: 10px;
  padding: 10px 14px;
  max-height: 360px;
  overflow: auto;
}
.notes-empty {
  padding: 4px 0;
}
.tabs {
  display: flex;
  flex-wrap: wrap;
  gap: 6px;
  margin-bottom: 12px;
}
.tab {
  display: inline-flex;
  align-items: center;
  gap: 6px;
  height: 28px;
  padding: 0 10px;
  border: 1px solid var(--lm-border);
  border-radius: 8px;
  background: transparent;
  color: var(--lm-text-2);
  font-size: 13px;
  cursor: pointer;
  transition: background-color 0.16s ease, color 0.16s ease, border-color 0.16s ease;
}
.tab:hover {
  background: var(--lm-hover);
  color: var(--lm-text);
}
.tab.on {
  border-color: var(--lm-accent);
  background: var(--lm-accent-bg);
  color: var(--lm-accent-text);
}
.tab .cnt {
  font-size: 11.5px;
  color: var(--lm-text-3);
  font-variant-numeric: tabular-nums;
}
.q {
  width: 240px;
}
.json {
  display: block;
  max-width: 420px;
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
}
.two {
  display: grid;
  grid-template-columns: 1fr 1fr;
  gap: 12px;
}
.mono :deep(textarea),
.mono :deep(input) {
  font-family: var(--lm-mono);
  font-size: 12.5px;
}
.kb {
  margin-left: 8px;
  font-weight: 400;
}
.count {
  text-align: right;
  margin-top: 6px;
  color: var(--lm-text-3);
}
.count.over {
  color: var(--lm-danger);
}
.md {
  font-size: 13.5px;
  line-height: 1.65;
}
.md :deep(pre) {
  background: var(--lm-code-bg);
  border-radius: 8px;
  padding: 10px 12px;
  overflow: auto;
}
.md :deep(code) {
  font-family: var(--lm-mono);
  font-size: 12.5px;
}
.md :deep(:not(pre) > code) {
  background: var(--lm-code-bg);
  border-radius: 4px;
  padding: 1px 5px;
}
.md :deep(p:first-child),
.md :deep(h1:first-child),
.md :deep(h2:first-child),
.md :deep(h3:first-child) {
  margin-top: 0;
}
</style>
