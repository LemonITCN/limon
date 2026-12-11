<script setup lang="ts">
import { computed, onMounted, ref, watch } from 'vue'
import { ChevronRight, Download, File, Folder, RefreshCw, Wrench } from 'lucide-vue-next'
import * as api from '@/api'
import InfoTip from '@/components/InfoTip.vue'
import { dateTime, permissionLabel } from '@/utils/format'
import { renderMarkdown, stripMarkdown } from '@/utils/markdown'

const PAGE = 50
const rows = ref<api.Session[]>([])
const users = ref<api.AdminUser[]>([])
const workers = ref<api.Worker[]>([])
const userId = ref<string | undefined>(undefined)
const loading = ref(false)
const more = ref(false)

async function load(append = false) {
  loading.value = true
  try {
    const before = append && rows.value.length ? rows.value[rows.value.length - 1].updated_at : undefined
    const r = await api.sessions({ user_id: userId.value, before, limit: PAGE })
    rows.value = append ? [...rows.value, ...r] : r
    more.value = r.length === PAGE
  } catch {
    /* 已统一提示 */
  } finally {
    loading.value = false
  }
}
onMounted(async () => {
  load()
  try {
    ;[users.value, workers.value] = await Promise.all([api.users(), api.workers()])
  } catch {
    /* 已统一提示 */
  }
})
watch(userId, () => load())

const userOptions = computed(() => users.value.map((u) => ({ value: u.id, label: u.username })))
const workerName = (id: string | null) => (id ? (workers.value.find((w) => w.id === id)?.name ?? id.slice(0, 8)) : '服务器')

const statusLabel: Record<string, [string, string]> = {
  idle: ['空闲', ''],
  running: ['运行中', 'ok'],
  waiting_confirm: ['等确认', 'warn'],
  error: ['出错', 'bad'],
}

const columns = [
  { title: '标题', key: 'title' },
  { title: '用户', key: 'user', width: 120 },
  { title: '模型', key: 'model', width: 200 },
  { title: '来源', key: 'source', width: 80 },
  { title: '状态', key: 'status', width: 100 },
  { title: '消息', key: 'count', width: 70 },
  { title: '更新', key: 'updated', width: 150 },
]

// ---------- 查看消息 ----------
const view = ref<{ open: boolean; s: api.Session | null; msgs: api.Message[]; loading: boolean }>({ open: false, s: null, msgs: [], loading: false })

async function open(s: api.Session) {
  view.value = { open: true, s, msgs: [], loading: true }
  try {
    view.value.msgs = await api.sessionMessages(s.id)
  } catch {
    /* 已统一提示 */
  } finally {
    view.value.loading = false
  }
}

function attName(m: api.Message, id: string) {
  return m.attachments.find((a) => a.id === id)?.name ?? id.slice(0, 8)
}

function prettyArgs(a: string) {
  try {
    return JSON.stringify(JSON.parse(a), null, 2)
  } catch {
    return a
  }
}

const customRow = (r: api.Session) => ({ onClick: () => open(r), style: 'cursor: pointer' })
</script>

<template>
  <div class="page">
    <div class="page-head">
      <h1>会话审计</h1>
      <InfoTip text="只读查看用户的会话内容。每次打开会话都会记入审计日志。" />
      <div class="spacer" />
      <a-select v-model:value="userId" :options="userOptions" allow-clear placeholder="全部用户" style="width: 180px" show-search option-filter-prop="label" />
      <a-button :loading="loading" @click="load()"><RefreshCw :size="14" /><span>刷新</span></a-button>
    </div>

    <div class="panel flush">
      <a-table :columns="columns" :data-source="rows" row-key="id" :loading="loading" :pagination="{ pageSize: 20, hideOnSinglePage: true, showSizeChanger: false }" :on-row="customRow" :scroll="{ x: 900 }">
        <template #bodyCell="{ column, record }">
          <template v-if="column.key === 'title'">
            <div class="title">{{ record.title || '（无标题）' }}</div>
            <div v-if="record.last_message_preview" class="preview muted">{{ stripMarkdown(record.last_message_preview) }}</div>
          </template>
          <template v-else-if="column.key === 'user'">{{ record.username ?? '—' }}</template>
          <template v-else-if="column.key === 'model'"><span class="mono secondary">{{ record.model.model_id }}</span></template>
          <template v-else-if="column.key === 'source'">{{ record.source === 'task' ? '定时任务' : '对话' }}</template>
          <template v-else-if="column.key === 'status'">
            <span class="status" :class="statusLabel[record.status]?.[1]">{{ statusLabel[record.status]?.[0] ?? record.status }}</span>
          </template>
          <template v-else-if="column.key === 'count'"><span class="num">{{ record.message_count }}</span></template>
          <template v-else-if="column.key === 'updated'"><span class="secondary">{{ dateTime(record.updated_at) }}</span></template>
        </template>
      </a-table>
      <div v-if="more" class="more"><a-button :loading="loading" @click="load(true)">加载更早的会话</a-button></div>
    </div>

    <a-drawer v-model:open="view.open" :title="view.s?.title || '会话'" :size="760" destroy-on-hidden>
      <div v-if="view.s" class="sess-meta">
        <span>{{ view.s.username }}</span>
        <span class="mono">{{ view.s.model.model_id }}</span>
        <span>{{ permissionLabel(view.s.permission) }}</span>
        <span>{{ dateTime(view.s.created_at) }} 创建</span>
      </div>
      <a-spin :spinning="view.loading">
        <a-empty v-if="!view.loading && !view.msgs.length" description="没有消息" />
        <div class="msgs">
          <template v-for="m in view.msgs" :key="m.id">
            <div v-if="m.role === 'user'" class="msg user">
              <div class="bubble md" v-html="renderMarkdown(m.text)" />
              <div v-if="m.attachments.length" class="atts">
                <span v-for="a in m.attachments" :key="a.id" class="att">{{ a.name }}</span>
              </div>
              <div v-if="m.refs?.length" class="atts">
                <a-tooltip v-for="r in m.refs" :key="r.worker_id + r.path" :title="`${workerName(r.worker_id)}：${r.path}`">
                  <span class="att ref"><Folder v-if="r.is_dir" :size="12" /><File v-else :size="12" />{{ r.path.split(/[\\/]/).filter(Boolean).pop() || r.path }}<span class="muted">@{{ workerName(r.worker_id) }}</span></span>
                </a-tooltip>
              </div>
              <div v-if="m.delivered?.length" class="delivered">
                <div v-for="d in m.delivered" :key="d.attachment_id + d.worker_id" class="dv" :class="{ fail: !d.ok }">
                  <Download :size="12" />
                  <span>{{ attName(m, d.attachment_id) }}</span>
                  <span class="muted">→ {{ workerName(d.worker_id) }}</span>
                  <span v-if="d.ok" class="mono muted">{{ d.path }}</span>
                  <span v-else>{{ d.error || '保存失败' }}</span>
                </div>
              </div>
            </div>
            <div v-else-if="m.role === 'assistant'" class="msg assistant">
              <details v-if="m.reasoning" class="reasoning">
                <summary>思考过程</summary>
                <div class="pre">{{ m.reasoning }}</div>
              </details>
              <div v-if="m.text" class="md" v-html="renderMarkdown(m.text)" />
              <div v-for="c in m.tool_calls" :key="c.id" class="call">
                <Wrench :size="13" />
                <span class="mono cname">{{ c.name }}</span>
                <span class="secondary csum">{{ c.summary }}</span>
                <span v-if="c.worker_id" class="muted cw">@{{ workerName(c.worker_id) }}</span>
                <details class="cargs">
                  <summary>参数</summary>
                  <pre class="code-block">{{ prettyArgs(c.arguments) }}</pre>
                </details>
              </div>
              <div v-if="m.usage" class="usage muted">输入 {{ m.usage.prompt }} · 输出 {{ m.usage.completion }}</div>
            </div>
            <details v-else-if="m.role === 'tool'" class="msg tool" :class="{ fail: !m.ok }">
              <summary>
                <ChevronRight :size="13" class="chev" />
                <span>{{ m.ok ? '结果' : '失败' }}</span>
                <span class="mono">{{ m.tool_name }}</span>
                <span v-if="m.worker_id" class="muted">@{{ workerName(m.worker_id) }}</span>
                <span v-if="m.attachments.length" class="muted">· {{ m.attachments.length }} 张图片</span>
              </summary>
              <pre class="code-block">{{ m.text }}</pre>
            </details>
            <div v-else-if="m.role === 'compaction'" class="msg notice">已压缩之前的对话</div>
            <div v-else class="msg notice">{{ m.text }}</div>
          </template>
        </div>
      </a-spin>
    </a-drawer>
  </div>
</template>

<style scoped>
.title {
  font-weight: 550;
}
.preview {
  font-size: 12px;
  max-width: 420px;
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
}
.more {
  display: flex;
  justify-content: center;
  padding: 12px;
  border-top: 1px solid var(--lm-border);
}
.sess-meta {
  display: flex;
  flex-wrap: wrap;
  gap: 6px 18px;
  font-size: 12.5px;
  color: var(--lm-text-2);
  padding-bottom: 14px;
  margin-bottom: 14px;
  border-bottom: 1px solid var(--lm-border);
}
.msgs {
  display: flex;
  flex-direction: column;
  gap: 14px;
}
.msg.user {
  align-self: flex-end;
  max-width: 85%;
  display: flex;
  flex-direction: column;
  align-items: flex-end;
  gap: 4px;
}
.bubble {
  background: var(--lm-surface-2);
  border: 1px solid var(--lm-border);
  border-radius: 16px;
  padding: 8px 14px;
}
.atts {
  display: flex;
  gap: 6px;
  flex-wrap: wrap;
}
.att {
  font-size: 12px;
  color: var(--lm-text-2);
  background: var(--lm-neutral-bg);
  border-radius: 6px;
  padding: 1px 8px;
}
.att.ref {
  display: inline-flex;
  align-items: center;
  gap: 4px;
}
.delivered {
  display: flex;
  flex-direction: column;
  align-items: flex-end;
  gap: 2px;
  font-size: 12px;
  color: var(--lm-text-2);
}
.dv {
  display: inline-flex;
  align-items: center;
  gap: 5px;
}
.dv.fail {
  color: var(--lm-danger);
}
.msg.assistant {
  display: flex;
  flex-direction: column;
  gap: 8px;
}
.reasoning summary,
.cargs summary {
  cursor: pointer;
  font-size: 12.5px;
  color: var(--lm-text-3);
}
.pre {
  white-space: pre-wrap;
  font-size: 13px;
  color: var(--lm-text-2);
  border-left: 2px solid var(--lm-border);
  padding-left: 10px;
  margin-top: 6px;
}
.call {
  display: flex;
  flex-wrap: wrap;
  align-items: center;
  gap: 6px;
  font-size: 13px;
  background: var(--lm-surface-2);
  border: 1px solid var(--lm-border);
  border-radius: 8px;
  padding: 6px 10px;
}
.cname {
  font-weight: 600;
}
.csum {
  flex: 1;
  min-width: 0;
}
.cargs {
  width: 100%;
}
.cargs pre {
  margin-top: 6px;
}
.usage {
  font-size: 12px;
}
.msg.tool {
  font-size: 13px;
}
.msg.tool summary {
  display: flex;
  align-items: center;
  gap: 6px;
  cursor: pointer;
  color: var(--lm-text-2);
  list-style: none;
}
.msg.tool summary::-webkit-details-marker {
  display: none;
}
.msg.tool[open] .chev {
  transform: rotate(90deg);
}
.msg.tool.fail summary {
  color: var(--lm-danger);
}
.msg.tool pre {
  margin-top: 6px;
}
.msg.notice {
  align-self: center;
  font-size: 12px;
  color: var(--lm-text-3);
}
.md {
  font-size: 14px;
  line-height: 1.65;
  word-break: break-word;
}
.md :deep(p) {
  margin: 0 0 8px;
}
.md :deep(p:last-child) {
  margin-bottom: 0;
}
.md :deep(pre) {
  background: var(--lm-code-bg);
  border-radius: 8px;
  padding: 10px 12px;
  overflow: auto;
  font-size: 12.5px;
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
.md :deep(table) {
  border-collapse: collapse;
  margin: 6px 0;
}
.md :deep(th),
.md :deep(td) {
  border: 1px solid var(--lm-border);
  padding: 4px 10px;
}
.md :deep(blockquote) {
  margin: 0 0 8px;
  padding-left: 12px;
  border-left: 3px solid var(--lm-border);
  color: var(--lm-text-2);
}
</style>
