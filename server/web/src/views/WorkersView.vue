<script setup lang="ts">
import { computed, onMounted, reactive, ref } from 'vue'
import { ArrowUpCircle, Monitor, Plus, RefreshCw, TerminalSquare } from 'lucide-vue-next'
import * as api from '@/api'
import CopyField from '@/components/CopyField.vue'
import InfoTip from '@/components/InfoTip.vue'
import McpDrawer from '@/components/McpDrawer.vue'
import McpTable from '@/components/McpTable.vue'
import { confirm, toast } from '@/utils/feedback'
import { ago, dateTime, osLabel, PERMISSIONS, permissionLabel } from '@/utils/format'

const tab = ref<'workers' | 'enrollments'>('workers')
const rows = ref<api.Worker[]>([])
const users = ref<api.AdminUser[]>([])
const enrolls = ref<api.Enrollment[]>([])
const loading = ref(false)

async function load() {
  loading.value = true
  try {
    const [w, u, e] = await Promise.all([api.workers(), api.users(), api.enrollments()])
    rows.value = w
    users.value = u
    enrolls.value = e
  } catch {
    /* 已统一提示 */
  } finally {
    loading.value = false
  }
}
onMounted(load)

const userOptions = computed(() => users.value.map((u) => ({ value: u.id, label: u.username })))
const userName = (id: string) => users.value.find((u) => u.id === id)?.username ?? id.slice(0, 8)

const columns = [
  { title: '名字', key: 'name', width: 200 },
  { title: '主机', key: 'host' },
  { title: '版本', key: 'version', width: 110 },
  { title: '权限上限', key: 'perm', width: 150 },
  { title: '分配的用户', key: 'users' },
  { title: '最后在线', key: 'seen', width: 150 },
  { title: '', key: 'ops', width: 210, align: 'right' as const, fixed: (window.innerWidth >= 720 ? 'right' : undefined) as 'right' | undefined },
]

// ---------- 编辑 ----------
const edit = reactive({ open: false, worker: null as api.Worker | null, name: '', perm: 'full' as api.Permission, users: [] as string[], busy: false })

function openEdit(w: api.Worker) {
  Object.assign(edit, { open: true, worker: w, name: w.name, perm: w.admin_max_permission, users: [...w.users], busy: false })
}

async function saveEdit() {
  if (!edit.worker || !edit.name.trim()) return
  edit.busy = true
  try {
    await api.updateWorker(edit.worker.id, { name: edit.name.trim(), max_permission: edit.perm, users: edit.users })
    toast.success('已保存')
    edit.open = false
    load()
  } catch {
    /* 已统一提示 */
  } finally {
    edit.busy = false
  }
}

async function remove(w: api.Worker) {
  if (!(await confirm({ title: `删除 Worker「${w.name}」？`, content: '这台电脑会被注销，需要重新用注册码加入；它上面配置的 MCP 也会删除。', danger: true, okText: '删除' }))) return
  try {
    await api.deleteWorker(w.id)
    toast.success('已删除')
    load()
  } catch {
    /* 已统一提示 */
  }
}

async function upgrade(w: api.Worker) {
  if (!(await confirm({ title: `升级「${w.name}」？`, content: w.update_version ? `升级到 v${w.update_version}，期间这台 worker 会短暂离线。` : '让这台 worker 检查并安装新版本，期间会短暂离线。', okText: '升级' }))) return
  try {
    await api.upgradeWorker(w.id)
    toast.success('已通知 worker 升级')
  } catch {
    /* 已统一提示 */
  }
}

// ---------- worker 的 MCP ----------
const mcp = reactive({ open: false, worker: null as api.Worker | null, rows: [] as api.McpServer[], loading: false })
const mcpDrawer = reactive({ open: false, editing: null as api.McpServer | null, busy: false })

async function loadMcp() {
  if (!mcp.worker) return
  mcp.loading = true
  try {
    mcp.rows = await api.workerMcp(mcp.worker.id)
  } catch {
    /* 已统一提示 */
  } finally {
    mcp.loading = false
  }
}
function openMcp(w: api.Worker) {
  Object.assign(mcp, { open: true, worker: w, rows: [] })
  loadMcp()
}
function toInput(m: api.McpServer, patch: Partial<api.McpInput> = {}): api.McpInput {
  const { name, enabled, trusted, transport, command, args, env, cwd, url, headers } = m
  return { name, enabled, trusted, transport, command, args, env, cwd, url, headers, ...patch }
}
async function submitMcp(input: api.McpInput) {
  if (!mcp.worker) return
  mcpDrawer.busy = true
  try {
    if (mcpDrawer.editing) await api.putWorkerMcp(mcp.worker.id, mcpDrawer.editing.id, input)
    else await api.addWorkerMcp(mcp.worker.id, input)
    toast.success(mcpDrawer.editing ? '已保存' : '已添加')
    mcpDrawer.open = false
    loadMcp()
    load()
  } catch {
    /* 已统一提示 */
  } finally {
    mcpDrawer.busy = false
  }
}
async function toggleMcp(m: api.McpServer, on: boolean) {
  if (!mcp.worker) return
  try {
    await api.putWorkerMcp(mcp.worker.id, m.id, toInput(m, { enabled: on }))
    loadMcp()
  } catch {
    /* 已统一提示 */
  }
}
async function removeMcp(m: api.McpServer) {
  if (!mcp.worker) return
  if (!(await confirm({ title: `删除 MCP「${m.name}」？`, danger: true, okText: '删除' }))) return
  try {
    await api.delWorkerMcp(mcp.worker.id, m.id)
    toast.success('已删除')
    loadMcp()
    load()
  } catch {
    /* 已统一提示 */
  }
}

// ---------- 注册码 ----------
const enroll = reactive({ open: false, name: '', users: [] as string[], ttl: 24, busy: false, result: null as null | { code: string; command: string; expires_at: number } })

function openEnroll() {
  Object.assign(enroll, { open: true, name: '', users: [], ttl: 24, busy: false, result: null })
}
async function createEnroll() {
  enroll.busy = true
  try {
    const r = await api.createEnrollment({ name: enroll.name.trim(), users: enroll.users, ttl_hours: Math.max(1, Math.floor(enroll.ttl || 24)) })
    enroll.result = r
    load()
  } catch {
    /* 已统一提示 */
  } finally {
    enroll.busy = false
  }
}

const enrollColumns = [
  { title: '名字', key: 'name' },
  { title: '预先分配的用户', key: 'users' },
  { title: '创建', key: 'created', width: 190 },
  { title: '有效期至', key: 'expires', width: 160 },
  { title: '状态', key: 'state', width: 110 },
  { title: '', key: 'ops', width: 90, align: 'right' as const, fixed: (window.innerWidth >= 720 ? 'right' : undefined) as 'right' | undefined },
]
function enrollState(e: api.Enrollment): [string, string] {
  if (e.used_by) return ['已使用', 'ok']
  if (e.expires_at < Date.now()) return ['已过期', '']
  return ['可使用', 'warn']
}
async function revoke(e: api.Enrollment) {
  if (!(await confirm({ title: e.used_by || e.expires_at < Date.now() ? '删除这条注册码记录？' : '撤销这个注册码？', content: '撤销后它就不能再用来加入 worker。', danger: true, okText: '撤销' }))) return
  try {
    await api.deleteEnrollment(e.id)
    toast.success('已撤销')
    load()
  } catch {
    /* 已统一提示 */
  }
}
const workerName = (id: string) => rows.value.find((w) => w.id === id)?.name ?? id.slice(0, 8)
</script>

<template>
  <div class="page">
    <div class="page-head">
      <h1>Worker</h1>
      <InfoTip text="Worker 是装了 limon-worker 的电脑，大模型通过它执行命令、读写文件、操作界面。" />
      <div class="spacer" />
      <a-button :loading="loading" @click="load"><RefreshCw :size="14" /><span>刷新</span></a-button>
      <a-button type="primary" @click="openEnroll"><Plus :size="15" /><span>添加 Worker</span></a-button>
    </div>

    <a-tabs v-model:active-key="tab">
      <a-tab-pane key="workers" :tab="`电脑（${rows.length}）`">
        <div class="panel flush">
          <a-table :columns="columns" :data-source="rows" row-key="id" :loading="loading" :pagination="{ pageSize: 20, hideOnSinglePage: true }" :scroll="{ x: 1100 }">
            <template #bodyCell="{ column, record }">
              <template v-if="column.key === 'name'">
                <div class="name">
                  <span class="status" :class="record.online ? 'ok' : ''" />
                  <span class="wname">{{ record.name }}</span>
                  <a-tooltip v-if="record.has_gui" title="有图形界面"><Monitor :size="14" class="muted" /></a-tooltip>
                </div>
                <div class="muted small">{{ record.online ? '在线' : '离线' }}</div>
              </template>
              <template v-else-if="column.key === 'host'">
                <div>{{ record.hostname || '—' }}</div>
                <div class="muted small">
                  {{ osLabel(record.os) }}{{ record.arch ? ' / ' + record.arch : '' }}<template v-if="record.last_ip"> · <span class="mono">{{ record.last_ip }}</span></template>
                </div>
              </template>
              <template v-else-if="column.key === 'version'">
                <span class="mono">{{ record.version ? 'v' + record.version : '—' }}</span>
                <div v-if="record.update_version" class="small upd">可升级 v{{ record.update_version }}</div>
              </template>
              <template v-else-if="column.key === 'perm'">
                <div>{{ permissionLabel(record.max_permission) }}</div>
                <a-tooltip :title="`管理员设的上限：${permissionLabel(record.admin_max_permission)}；本机设的上限：${permissionLabel(record.local_max_permission)}。实际取两者中更严的。`">
                  <div class="muted small">管理员 {{ permissionLabel(record.admin_max_permission) }}</div>
                </a-tooltip>
              </template>
              <template v-else-if="column.key === 'users'">
                <span v-if="!record.users.length" class="muted">—</span>
                <a-tag v-for="u in record.users" :key="u" :bordered="false">{{ userName(u) }}</a-tag>
              </template>
              <template v-else-if="column.key === 'seen'">
                <span class="secondary">{{ record.online ? '现在' : ago(record.last_seen) }}</span>
              </template>
              <template v-else-if="column.key === 'ops'">
                <a-space :size="4">
                  <a-button size="small" @click="openMcp(record)">MCP<span v-if="record.mcp_count" class="cnt">{{ record.mcp_count }}</span></a-button>
                  <a-button size="small" @click="openEdit(record)">编辑</a-button>
                  <a-tooltip title="立即升级">
                    <a-button size="small" :disabled="!record.online" aria-label="立即升级" @click="upgrade(record)"><ArrowUpCircle :size="14" /></a-button>
                  </a-tooltip>
                  <a-button size="small" danger @click="remove(record)">删除</a-button>
                </a-space>
              </template>
            </template>
          </a-table>
        </div>
      </a-tab-pane>
      <a-tab-pane key="enrollments" tab="注册码">
        <div class="panel flush">
          <a-table :columns="enrollColumns" :data-source="enrolls" row-key="id" :loading="loading" :pagination="{ pageSize: 20, hideOnSinglePage: true }" :scroll="{ x: 800 }">
            <template #bodyCell="{ column, record }">
              <template v-if="column.key === 'name'">{{ record.name || '（未命名）' }}</template>
              <template v-else-if="column.key === 'users'">
                <span v-if="!record.users.length" class="muted">—</span>
                <a-tag v-for="u in record.users" :key="u" :bordered="false">{{ userName(u) }}</a-tag>
              </template>
              <template v-else-if="column.key === 'created'">
                <span class="secondary">{{ dateTime(record.created_at) }}</span>
                <span class="muted small"> · {{ record.created_by }}</span>
              </template>
              <template v-else-if="column.key === 'expires'"><span class="secondary">{{ dateTime(record.expires_at) }}</span></template>
              <template v-else-if="column.key === 'state'">
                <span class="status" :class="enrollState(record)[1]">{{ enrollState(record)[0] }}</span>
                <div v-if="record.used_by" class="muted small">{{ workerName(record.used_by) }}</div>
              </template>
              <template v-else-if="column.key === 'ops'">
                <a-button size="small" danger @click="revoke(record)">{{ record.used_by || record.expires_at < Date.now() ? '删除' : '撤销' }}</a-button>
              </template>
            </template>
          </a-table>
        </div>
      </a-tab-pane>
    </a-tabs>

    <!-- 编辑 worker -->
    <a-modal v-model:open="edit.open" :title="`编辑 ${edit.worker?.name ?? ''}`" ok-text="保存" cancel-text="取消" :confirm-loading="edit.busy" :ok-button-props="{ disabled: !edit.name.trim() }" @ok="saveEdit">
      <a-form layout="vertical">
        <a-form-item label="名字">
          <a-input v-model:value="edit.name" :maxlength="60" />
        </a-form-item>
        <a-form-item>
          <template #label>权限上限 <InfoTip text="管理员设的上限。电脑本机也可以设上限，实际生效的是两者中更严的那个。" /></template>
          <a-select v-model:value="edit.perm" :options="PERMISSIONS" />
        </a-form-item>
        <a-form-item label="分配的用户">
          <a-select v-model:value="edit.users" mode="multiple" :options="userOptions" placeholder="不分配" />
        </a-form-item>
      </a-form>
    </a-modal>

    <!-- worker 的 MCP -->
    <a-drawer v-model:open="mcp.open" :title="`MCP · ${mcp.worker?.name ?? ''}`" :size="920">
      <template #extra>
        <a-space>
          <a-button size="small" :loading="mcp.loading" @click="loadMcp"><RefreshCw :size="14" /><span>刷新</span></a-button>
          <a-button size="small" type="primary" @click="Object.assign(mcpDrawer, { open: true, editing: null })"><Plus :size="14" /><span>添加</span></a-button>
        </a-space>
      </template>
      <a-alert v-if="mcp.worker && !mcp.worker.online" type="info" show-icon message="这台 worker 不在线，配置会在它上线后下发。" class="gap" />
      <McpTable :rows="mcp.rows" :loading="mcp.loading" @edit="(m) => Object.assign(mcpDrawer, { open: true, editing: m })" @remove="removeMcp" @toggle="toggleMcp" />
    </a-drawer>
    <McpDrawer v-model:open="mcpDrawer.open" :editing="mcpDrawer.editing" :busy="mcpDrawer.busy" :where="mcp.worker?.name" @submit="submitMcp" />

    <!-- 添加 worker -->
    <a-modal v-model:open="enroll.open" title="添加 Worker" :footer="null" :width="560" destroy-on-hidden>
      <a-form v-if="!enroll.result" layout="vertical">
        <a-form-item>
          <template #label>名字 <InfoTip text="可以留空，加入时用电脑的主机名。" /></template>
          <a-input v-model:value="enroll.name" :maxlength="60" placeholder="例如 办公室 Mac" />
        </a-form-item>
        <a-form-item label="预先分配的用户">
          <a-select v-model:value="enroll.users" mode="multiple" :options="userOptions" placeholder="不分配" />
        </a-form-item>
        <a-form-item>
          <template #label>注册码有效期 <InfoTip text="这段时间内没加入就作废；加入后的 worker 长期有效。" /></template>
          <a-space-compact>
            <a-input-number v-model:value="enroll.ttl" :min="1" :max="720" style="width: 140px" />
            <a-button disabled class="addon">小时</a-button>
          </a-space-compact>
        </a-form-item>
        <div class="foot">
          <a-button @click="enroll.open = false">取消</a-button>
          <a-button type="primary" :loading="enroll.busy" @click="createEnroll">生成注册码</a-button>
        </div>
      </a-form>
      <div v-else class="result">
        <a-alert type="success" show-icon :message="`注册码已生成，${dateTime(enroll.result.expires_at)} 前有效，只能用一次`" />
        <div class="label"><TerminalSquare :size="14" /> 在要加入的电脑上安装 limon-worker 后运行</div>
        <CopyField :value="enroll.result.command" block />
        <div class="label">注册码</div>
        <CopyField :value="enroll.result.code" block />
        <div class="foot">
          <a-button type="primary" @click="enroll.open = false">完成</a-button>
        </div>
      </div>
    </a-modal>
  </div>
</template>

<style scoped>
.name {
  display: flex;
  align-items: center;
  gap: 8px;
}
.wname {
  font-weight: 550;
}
.small {
  font-size: 12px;
}
.upd {
  color: var(--lm-accent-text);
}
.cnt {
  margin-left: 6px;
  color: var(--lm-text-3);
}
.gap {
  margin-bottom: 14px;
}
.foot {
  display: flex;
  justify-content: flex-end;
  gap: 8px;
  margin-top: 8px;
}
.result {
  display: flex;
  flex-direction: column;
  gap: 10px;
}
.label {
  display: flex;
  align-items: center;
  gap: 6px;
  font-size: 13px;
  color: var(--lm-text-2);
  margin-top: 6px;
}
.addon {
  cursor: default;
}
</style>
