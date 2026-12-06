<script setup lang="ts">
import { computed, reactive, ref, watch } from 'vue'
import { useRoute, useRouter } from 'vue-router'
import { ChevronLeft, ChevronRight, MessageSquarePlus, Monitor, Plus, RefreshCw } from 'lucide-vue-next'
import type { McpInput, McpServer as AdminMcp } from '@/api'
import InfoTip from '@/components/InfoTip.vue'
import McpList from '../components/McpList.vue'
import McpDrawer from '@/components/McpDrawer.vue'
import PageHeader from '../components/PageHeader.vue'
import * as api from '../api'
import { chat } from '../store'
import { ui } from '../ui'
import { ago, osLabel, permissionLabel } from '@/utils/format'
import { confirm, toast } from '@/utils/feedback'

// Worker（docs/ui.md 3.3、3.4）：列表 + 详情（信息、权限上限、这台电脑上的 MCP）
const route = useRoute()
const router = useRouter()

const selectedId = computed(() => (typeof route.params.id === 'string' ? route.params.id : ''))
const current = computed(() => chat.workers.find((w) => w.id === selectedId.value) ?? null)
const sorted = computed(() => [...chat.workers].sort((a, b) => Number(b.online) - Number(a.online) || a.name.localeCompare(b.name, 'zh-CN')))

// 宽屏没选时默认选第一台
watch(
  () => [selectedId.value, sorted.value.length, ui.compact] as const,
  () => {
    if (!selectedId.value && !ui.compact && sorted.value.length) router.replace('/workers/' + sorted.value[0].id)
  },
  { immediate: true },
)

function statusText(w: api.WorkerInfo) {
  return w.online ? '在线' : `离线 · ${ago(w.last_seen)}`
}

async function reloadWorkers() {
  try {
    chat.workers = await api.workers()
  } catch {
    /* 已统一提示 */
  }
  loadMcp()
}

// ---------- MCP ----------
const mcps = ref<AdminMcp[]>([])
const mcpLoading = ref(false)
async function loadMcp() {
  const id = selectedId.value
  if (!id) return
  mcpLoading.value = true
  try {
    const l = await api.workerMcp(id)
    if (id === selectedId.value) mcps.value = l as unknown as AdminMcp[]
  } catch {
    mcps.value = []
  } finally {
    mcpLoading.value = false
  }
}
watch(selectedId, () => {
  mcps.value = []
  loadMcp()
}, { immediate: true })

const dr = reactive({ open: false, editing: null as AdminMcp | null, busy: false })
function openCreate() {
  dr.editing = null
  dr.open = true
}
function strip(m: McpInput): api.McpInput {
  return { name: m.name, enabled: m.enabled, trusted: m.trusted, transport: m.transport, command: m.command, args: m.args, env: m.env, cwd: m.cwd, url: m.url, headers: m.headers }
}
async function submit(m: McpInput) {
  const wid = selectedId.value
  if (!wid) return
  dr.busy = true
  try {
    if (dr.editing) await api.putWorkerMcp(wid, dr.editing.id, strip(m))
    else await api.addWorkerMcp(wid, strip(m))
    toast.success(dr.editing ? '已保存' : '已添加')
    dr.open = false
    loadMcp()
  } catch {
    /* 已统一提示 */
  } finally {
    dr.busy = false
  }
}
async function remove(m: AdminMcp) {
  if (!(await confirm({ title: `删除 MCP「${m.name}」？`, content: '这台电脑上的这个 MCP 配置会被删除。', okText: '删除', danger: true }))) return
  try {
    await api.delWorkerMcp(selectedId.value, m.id)
    loadMcp()
  } catch {
    /* 已统一提示 */
  }
}
async function toggle(m: AdminMcp, v: boolean) {
  try {
    await api.putWorkerMcp(selectedId.value, m.id, strip({ ...m, enabled: v }))
    loadMcp()
  } catch {
    /* 已统一提示 */
  }
}

function newChat() {
  if (current.value) router.push({ path: '/', query: { worker: current.value.id } })
}
</script>

<template>
  <div class="cpage">
    <PageHeader :title="ui.compact && current ? current.name : 'Worker'">
      <a-tooltip title="刷新"><a-button type="text" aria-label="刷新" @click="reloadWorkers"><RefreshCw :size="16" /></a-button></a-tooltip>
    </PageHeader>
    <div class="body" :class="{ compact: ui.compact }">
      <nav v-if="!ui.compact || !current" class="list">
        <div v-if="!chat.workers.length" class="empty">
          <Monitor :size="36" :stroke-width="1.4" />
          <div>管理员还没有给你分配 Worker</div>
        </div>
        <button v-for="w in sorted" :key="w.id" type="button" class="wi" :class="{ on: w.id === selectedId }" @click="router.replace('/workers/' + w.id)">
          <span class="wic"><Monitor :size="18" /></span>
          <span class="wm">
            <span class="wn">{{ w.name }}</span>
            <span class="ws"><span class="dot" :class="{ on: w.online }" />{{ statusText(w) }}</span>
            <span class="wh">{{ osLabel(w.os) }} · {{ w.hostname }}</span>
          </span>
          <span v-if="w.mcp_count" class="mc">MCP {{ w.mcp_count }}</span>
          <ChevronRight v-if="ui.compact" :size="16" class="chev" />
        </button>
      </nav>

      <div v-if="current" class="detail">
        <button v-if="ui.compact" type="button" class="back" @click="router.replace('/workers')"><ChevronLeft :size="16" />Worker</button>
        <div class="inner">
          <div class="head">
            <span class="hic"><Monitor :size="24" /></span>
            <div class="hm">
              <div class="hn">{{ current.name }}</div>
              <div class="ws"><span class="dot" :class="{ on: current.online }" />{{ statusText(current) }}</div>
            </div>
            <a-button type="primary" @click="newChat"><MessageSquarePlus :size="15" /><span>用它开新会话</span></a-button>
          </div>

          <div class="ch-card-title">信息</div>
          <div class="ch-card">
            <div class="ch-row"><div class="lbl">主机名</div><span class="secondary">{{ current.hostname || '—' }}</span></div>
            <div class="ch-row"><div class="lbl">系统 / 架构</div><span class="secondary">{{ osLabel(current.os) }} / {{ current.arch }}</span></div>
            <div class="ch-row">
              <div class="lbl">版本</div>
              <span class="secondary">{{ current.version || '—' }}<template v-if="current.update_version">（可升级到 {{ current.update_version }}）</template></span>
            </div>
            <div class="ch-row"><div class="lbl">图形界面</div><span class="secondary">{{ current.has_gui ? '有' : '没有（不能截屏和操作鼠标键盘）' }}</span></div>
            <div class="ch-row">
              <div class="lbl">权限上限 <InfoTip text="管理员设置的上限与这台电脑本机设置的上限取较严的一个。会话里选的档位超过上限时按上限执行。" /></div>
              <span class="secondary">{{ permissionLabel(current.max_permission) }}</span>
            </div>
          </div>

          <div class="ch-card-title row">
            这台电脑上的 MCP
            <InfoTip text="由这台电脑自己启动或连接的 MCP，可以用本地命令（stdio）或 HTTP。引用这台电脑的会话里，模型能用它们的工具。" />
            <span class="sp" />
            <a-button size="small" type="primary" @click="openCreate"><Plus :size="14" /><span>添加</span></a-button>
          </div>
          <div class="ch-card"><McpList :rows="mcps" :loading="mcpLoading" @edit="(m: AdminMcp) => ((dr.editing = m), (dr.open = true))" @remove="remove" @toggle="toggle" /></div>
        </div>
      </div>
    </div>
    <McpDrawer v-model:open="dr.open" :editing="dr.editing" :busy="dr.busy" :where="current?.name" @submit="submit" />
  </div>
</template>

<style scoped>
.cpage {
  display: flex;
  flex-direction: column;
  height: 100%;
  min-height: 0;
}
.body {
  flex: 1;
  min-height: 0;
  display: flex;
}
.list {
  width: 300px;
  flex: none;
  padding: 10px 8px;
  border-right: 1px solid var(--lm-border);
  overflow-y: auto;
}
.body.compact .list {
  width: 100%;
  border-right: 0;
}
.empty {
  display: flex;
  flex-direction: column;
  align-items: center;
  gap: 10px;
  padding: 60px 10px;
  color: var(--lm-text-3);
  font-size: 13px;
  text-align: center;
}
.wi {
  display: flex;
  align-items: center;
  gap: 10px;
  width: 100%;
  padding: 10px;
  border: 0;
  border-radius: 10px;
  background: transparent;
  color: var(--lm-text);
  text-align: left;
  cursor: pointer;
}
.wi:hover {
  background: var(--ch-hover);
}
.wi.on {
  background: var(--ch-active);
}
.wic,
.hic {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  width: 36px;
  height: 36px;
  border-radius: 9px;
  background: var(--ch-hover);
  color: var(--lm-text-2);
  flex: none;
}
.hic {
  width: 48px;
  height: 48px;
  border-radius: 12px;
}
.wm {
  flex: 1;
  min-width: 0;
  display: flex;
  flex-direction: column;
}
.wn {
  font-size: 14px;
  font-weight: 600;
}
.ws {
  display: inline-flex;
  align-items: center;
  gap: 5px;
  font-size: 12px;
  color: var(--lm-text-2);
}
.wh {
  font-size: 12px;
  color: var(--lm-text-3);
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
}
.dot {
  width: 7px;
  height: 7px;
  border-radius: 50%;
  background: var(--lm-text-3);
}
.dot.on {
  background: var(--lm-success);
}
.mc {
  font-size: 11.5px;
  color: var(--lm-text-3);
  flex: none;
}
.chev {
  color: var(--lm-text-3);
}
.detail {
  flex: 1;
  min-width: 0;
  overflow-y: auto;
}
.inner {
  max-width: 860px;
  padding: 20px 28px 48px;
}
.body.compact .inner {
  padding: 8px 16px 40px;
}
.back {
  display: inline-flex;
  align-items: center;
  gap: 2px;
  margin: 10px 0 0 8px;
  border: 0;
  background: transparent;
  color: var(--lm-text-2);
  font-size: 13.5px;
  cursor: pointer;
}
.head {
  display: flex;
  align-items: center;
  gap: 14px;
  flex-wrap: wrap;
  margin-bottom: 6px;
}
.hm {
  flex: 1;
  min-width: 0;
}
.hn {
  font-size: 18px;
  font-weight: 650;
}
.row {
  display: flex;
  align-items: center;
  gap: 2px;
}
.sp {
  flex: 1;
}
</style>
