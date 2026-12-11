<script setup lang="ts">
import { computed, reactive, ref, watch } from 'vue'
import { ChevronRight, Ellipsis, Pencil, Plus, Search, Table2, Trash2 } from 'lucide-vue-next'
import * as api from '../api'
import { ui } from '../ui'
import { timeFull } from '../util'
import { confirm, toast } from '@/utils/feedback'
import { errorText } from '@/api'

// 定时任务的数据存储（docs/spec.md 8.2）：按表列出，点表看行；可新增、改、删行，删整表、重命名表
const props = defineProps<{ taskId: string; tables?: api.TaskTable[] }>()

const tables = ref<api.TaskTable[]>(props.tables ?? [])
const loadingTables = ref(false)

async function loadTables() {
  loadingTables.value = true
  try {
    tables.value = (await api.taskTables(props.taskId)).tables
  } catch {
    /* 已统一提示 */
  } finally {
    loadingTables.value = false
  }
}
watch(
  () => props.taskId,
  () => {
    tables.value = props.tables ?? []
    loadTables()
  },
  { immediate: true },
)

// ---------- 一张表 ----------
const PAGE = 50
const tv = reactive({ open: false, table: '', q: '', rows: [] as api.TaskDataRow[], total: 0, loading: false })
let seq = 0

function openTable(name: string) {
  Object.assign(tv, { open: true, table: name, q: '', rows: [], total: 0 })
  loadRows(true)
}

async function loadRows(reset: boolean) {
  const my = ++seq
  tv.loading = true
  try {
    const r = await api.taskRows(props.taskId, tv.table, { q: tv.q.trim() || undefined, limit: PAGE, offset: reset ? 0 : tv.rows.length })
    if (my !== seq) return
    tv.rows = reset ? r.rows : tv.rows.concat(r.rows)
    tv.total = r.total
  } catch {
    /* 已统一提示 */
  } finally {
    if (my === seq) tv.loading = false
  }
}

let qTimer: number | undefined
watch(
  () => tv.q,
  () => {
    if (!tv.open) return
    window.clearTimeout(qTimer)
    qTimer = window.setTimeout(() => loadRows(true), 300)
  },
)

const preview = (d: unknown) => {
  try {
    return JSON.stringify(d)
  } catch {
    return String(d)
  }
}

const tableMenu = { items: [
  { key: 'rename', label: '重命名表' },
  { key: 'drop', label: '删除整张表', danger: true },
], onClick: (e: { key: string | number }) => (e.key === 'rename' ? openRename() : dropTable()) }

async function dropTable() {
  const name = tv.table
  if (!(await confirm({ title: `删除表「${name}」？`, content: `表里的 ${tv.total} 行数据会一起删除，不能恢复。`, okText: '删除', danger: true }))) return
  try {
    await api.deleteTaskRows(props.taskId, { table: name, all: true })
    toast.success('已删除')
    tv.open = false
    loadTables()
  } catch {
    /* 已统一提示 */
  }
}

async function deleteRow(r: api.TaskDataRow) {
  if (!(await confirm({ title: `删除「${r.key}」这一行？`, okText: '删除', danger: true }))) return
  try {
    await api.deleteTaskRows(props.taskId, { table: tv.table, keys: [r.key] })
    tv.rows = tv.rows.filter((x) => x.key !== r.key)
    tv.total = Math.max(0, tv.total - 1)
    loadTables()
  } catch {
    /* 已统一提示 */
  }
}

// ---------- 重命名 ----------
const rn = reactive({ open: false, to: '', busy: false, error: '' })
function openRename() {
  Object.assign(rn, { open: true, to: tv.table, busy: false, error: '' })
}
async function doRename() {
  const to = rn.to.trim()
  if (!to || to === tv.table) {
    rn.open = false
    return
  }
  rn.busy = true
  rn.error = ''
  try {
    await api.renameTaskTable(props.taskId, tv.table, to)
    tv.table = to
    rn.open = false
    toast.success('已重命名')
    loadTables()
  } catch (e) {
    rn.error = errorText(e)
  } finally {
    rn.busy = false
  }
}

// ---------- 编辑一行 ----------
const re = reactive({ open: false, isNew: false, key: '', json: '', busy: false, error: '' })
function openRow(r: api.TaskDataRow | null) {
  Object.assign(re, { open: true, isNew: !r, key: r?.key ?? '', json: r ? JSON.stringify(r.data, null, 2) : '{\n  \n}', busy: false, error: '' })
}
const jsonError = computed(() => {
  if (!re.open) return ''
  try {
    const v = JSON.parse(re.json)
    if (!v || typeof v !== 'object' || Array.isArray(v)) return '内容必须是 JSON 对象（以 { 开头）'
    return ''
  } catch (e) {
    return 'JSON 格式不对：' + (e instanceof Error ? e.message : String(e))
  }
})
async function saveRow() {
  const key = re.key.trim()
  if (!key) {
    re.error = '请填写 key'
    return
  }
  if (jsonError.value) return
  if (re.isNew && tv.rows.some((x) => x.key === key)) {
    re.error = '这个 key 已存在，请直接编辑那一行'
    return
  }
  re.busy = true
  re.error = ''
  try {
    await api.putTaskRows(props.taskId, tv.table, [{ key, data: JSON.parse(re.json) as Record<string, unknown> }])
    re.open = false
    toast.success('已保存')
    loadRows(true)
    loadTables()
  } catch (e) {
    re.error = errorText(e)
  } finally {
    re.busy = false
  }
}
</script>

<template>
  <div class="tdata">
    <div v-if="!tables.length" class="none">{{ loadingTables ? '正在读取…' : '还没有数据' }}</div>
    <div v-else class="tables">
      <button v-for="t in tables" :key="t.name" type="button" class="tbl" @click="openTable(t.name)">
        <Table2 :size="15" class="tbl-ic" />
        <span class="tbl-name">{{ t.name }}</span>
        <span class="tbl-rows">{{ t.rows }} 行</span>
        <ChevronRight :size="15" class="tbl-go" />
      </button>
    </div>

    <a-drawer v-model:open="tv.open" :title="tv.table" :size="ui.compact ? '100%' : 560" destroy-on-hidden>
      <template #extra>
        <a-dropdown :trigger="['click']" :menu="tableMenu" placement="bottomRight">
          <a-button type="text" aria-label="表操作"><Ellipsis :size="16" /></a-button>
        </a-dropdown>
      </template>
      <div class="tv-bar">
        <a-input v-model:value="tv.q" allow-clear placeholder="按 key 或内容筛选" class="tv-q">
          <template #prefix><Search :size="14" class="muted-ic" /></template>
        </a-input>
        <a-button type="primary" @click="openRow(null)"><Plus :size="15" /><span>新增行</span></a-button>
      </div>
      <div class="tv-count">{{ tv.q.trim() ? `筛选出 ${tv.total} 行` : `共 ${tv.total} 行` }}</div>
      <div v-if="tv.loading && !tv.rows.length" class="none"><a-spin /></div>
      <div v-else-if="!tv.rows.length" class="none">{{ tv.q.trim() ? '没有符合的行' : '这张表是空的' }}</div>
      <div v-else class="drows">
        <div v-for="r in tv.rows" :key="r.key" class="drow">
          <div class="row-head">
            <span class="row-key">{{ r.key }}</span>
            <span class="row-time">{{ timeFull(r.updated_at) }}</span>
            <span class="row-acts">
              <a-tooltip title="编辑"><button type="button" class="ib" aria-label="编辑" @click="openRow(r)"><Pencil :size="14" /></button></a-tooltip>
              <a-tooltip title="删除"><button type="button" class="ib danger" aria-label="删除" @click="deleteRow(r)"><Trash2 :size="14" /></button></a-tooltip>
            </span>
          </div>
          <div class="row-data">{{ preview(r.data) }}</div>
        </div>
        <div v-if="tv.rows.length < tv.total" class="more">
          <a-button :loading="tv.loading" @click="loadRows(false)">加载更多（{{ tv.rows.length }} / {{ tv.total }}）</a-button>
        </div>
      </div>
    </a-drawer>

    <a-modal v-model:open="re.open" :title="re.isNew ? '新增行' : '编辑行'" :width="560" ok-text="保存" cancel-text="取消" :confirm-loading="re.busy" :ok-button-props="{ disabled: !!jsonError || !re.key.trim() }" destroy-on-hidden @ok="saveRow">
      <a-form layout="vertical">
        <a-form-item label="key">
          <a-input v-model:value="re.key" :disabled="!re.isNew" class="mono" :maxlength="200" />
        </a-form-item>
        <a-form-item label="内容（JSON 对象）" :validate-status="jsonError ? 'error' : undefined" :help="jsonError || undefined">
          <a-textarea v-model:value="re.json" :auto-size="{ minRows: 8, maxRows: 22 }" class="mono" spellcheck="false" />
        </a-form-item>
      </a-form>
      <a-alert v-if="re.error" type="error" :message="re.error" show-icon />
    </a-modal>

    <a-modal v-model:open="rn.open" title="重命名表" :width="420" ok-text="保存" cancel-text="取消" :confirm-loading="rn.busy" :ok-button-props="{ disabled: !rn.to.trim() }" destroy-on-hidden @ok="doRename">
      <a-input v-model:value="rn.to" :maxlength="40" @press-enter="doRename" />
      <a-alert v-if="rn.error" type="error" :message="rn.error" show-icon class="rn-err" />
    </a-modal>
  </div>
</template>

<style scoped>
.none {
  padding: 14px 0;
  font-size: 13px;
  color: var(--lm-text-3);
  text-align: center;
}
.tdata > .none {
  text-align: left;
  padding: 2px 0;
}
.tables {
  border: 1px solid var(--lm-border);
  border-radius: 10px;
  overflow: hidden;
}
.tbl {
  display: flex;
  align-items: center;
  gap: 10px;
  width: 100%;
  padding: 10px 12px;
  border: 0;
  background: transparent;
  color: var(--lm-text);
  font: inherit;
  font-size: 13.5px;
  text-align: left;
  cursor: pointer;
  transition: background 0.15s ease-out;
}
.tbl + .tbl {
  border-top: 1px solid var(--lm-border);
}
.tbl:hover {
  background: var(--ch-hover);
}
.tbl-ic,
.tbl-go,
.muted-ic {
  flex: none;
  color: var(--lm-text-3);
}
.tbl-name {
  flex: 1;
  min-width: 0;
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
  font-family: var(--lm-mono);
  font-size: 13px;
}
.tbl-rows {
  flex: none;
  font-size: 12.5px;
  color: var(--lm-text-2);
  font-variant-numeric: tabular-nums;
}
.tv-bar {
  display: flex;
  gap: 8px;
}
.tv-q {
  flex: 1;
}
.tv-count {
  margin: 10px 0 8px;
  font-size: 12px;
  color: var(--lm-text-3);
}
.drows {
  display: flex;
  flex-direction: column;
  gap: 8px;
}
.drow {
  padding: 10px 12px;
  border: 1px solid var(--lm-border);
  border-radius: 10px;
  background: var(--ch-main);
}
.row-head {
  display: flex;
  align-items: center;
  gap: 10px;
  min-height: 24px;
}
.row-key {
  flex: 1;
  min-width: 0;
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
  font-family: var(--lm-mono);
  font-size: 13px;
  font-weight: 600;
}
.row-time {
  flex: none;
  font-size: 12px;
  color: var(--lm-text-3);
}
.row-acts {
  flex: none;
  display: inline-flex;
  gap: 2px;
}
.ib {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  width: 26px;
  height: 26px;
  border: 0;
  border-radius: 6px;
  background: transparent;
  color: var(--lm-text-2);
  cursor: pointer;
  transition: background 0.15s ease-out, color 0.15s ease-out;
}
.ib:hover {
  background: var(--ch-hover);
  color: var(--lm-text);
}
.ib.danger:hover {
  color: var(--lm-danger);
}
.row-data {
  margin-top: 4px;
  font-family: var(--lm-mono);
  font-size: 12px;
  line-height: 1.55;
  color: var(--lm-text-2);
  word-break: break-all;
  display: -webkit-box;
  -webkit-line-clamp: 3;
  -webkit-box-orient: vertical;
  overflow: hidden;
}
.more {
  text-align: center;
  padding: 6px 0;
}
.mono {
  font-family: var(--lm-mono);
  font-size: 12.5px;
}
.rn-err {
  margin-top: 12px;
}
</style>
