<script setup lang="ts">
import { computed, onMounted, reactive, ref, watch } from 'vue'
import { useRouter } from 'vue-router'
import dayjs, { type Dayjs } from 'dayjs'
import { CalendarClock, CircleCheck, CircleX, Clock, MinusCircle, Monitor, Pencil, Play, Plus } from 'lucide-vue-next'
import InfoTip from '@/components/InfoTip.vue'
import PageHeader from '../components/PageHeader.vue'
import FoldText from '../components/FoldText.vue'
import TaskData from '../components/TaskData.vue'
import * as api from '../api'
import { chat, workerName } from '../store'
import { cronNext, defaultPlan, describeSchedule, planToSchedule, scheduleToPlan, timeFull, timeLabel, WEEKDAYS, type Plan, type PlanKind } from '../util'
import { ui } from '../ui'
import { confirm, toast } from '@/utils/feedback'
import { PERMISSIONS } from '@/utils/format'
import { stripMarkdown } from '@/utils/markdown'

// 定时任务（docs/ui.md 3.7）
const router = useRouter()
const list = ref<api.Task[]>([])
const loading = ref(false)

async function load() {
  loading.value = true
  try {
    list.value = await api.tasks()
  } catch {
    /* 已统一提示 */
  } finally {
    loading.value = false
  }
}
onMounted(load)

/** 任务里属于「设置」的那部分（提交更新时只带这些） */
function inputOf(t: api.Task): api.TaskInput {
  const c = JSON.parse(JSON.stringify(t)) as api.Task
  return {
    name: c.name,
    workers: c.workers,
    model: c.model,
    prompt: c.prompt,
    permission: c.permission,
    disabled_mcp: c.disabled_mcp,
    schedule: c.schedule,
    missed: c.missed,
    reuse_session: c.reuse_session,
    notify: c.notify,
    enabled: c.enabled,
  }
}

async function toggleEnabled(t: api.Task, v: boolean) {
  try {
    await api.updateTask(t.id, { ...inputOf(t), enabled: v })
    load()
  } catch {
    /* 已统一提示 */
  }
}

// ---------- 编辑 ----------
const KINDS: { value: PlanKind; label: string }[] = [
  { value: 'daily', label: '每天' },
  { value: 'weekly', label: '每周' },
  { value: 'hourly', label: '每小时' },
  { value: 'interval', label: '间隔' },
  { value: 'cron', label: 'Cron' },
  { value: 'once', label: '一次' },
]

function blank(): api.TaskInput {
  const m = chat.models.find((x) => x.kind !== 'image') ?? chat.models[0]
  return {
    name: '',
    workers: [],
    model: m ? { provider_id: m.provider_id, model_id: m.model_id } : { provider_id: '', model_id: '' },
    prompt: '',
    permission: 'confirm',
    disabled_mcp: [],
    schedule: { kind: 'cron', expr: '0 9 * * *', tz: '' },
    missed: 'catch_up',
    reuse_session: false,
    notify: { on_success: false, on_failure: true },
    enabled: true,
  }
}

const ed = reactive({ open: false, task: null as api.Task | null, busy: false, running: false })
const notes = ref('')

// 提示词、笔记的单独编辑界面（二级抽屉）
const txt = reactive({ open: false, kind: 'prompt' as 'prompt' | 'notes', value: '', busy: false })
function openText(kind: 'prompt' | 'notes') {
  Object.assign(txt, { open: true, kind, value: kind === 'prompt' ? form.value.prompt : notes.value, busy: false })
}
async function doneText() {
  if (txt.kind === 'prompt') {
    if (!txt.value.trim()) return
    form.value.prompt = txt.value
    txt.open = false
    return
  }
  if (!ed.task) return
  txt.busy = true
  try {
    await api.putTaskNotes(ed.task.id, txt.value)
    notes.value = txt.value
    ed.task.notes = txt.value
    txt.open = false
    toast.success('笔记已保存')
  } catch {
    /* 已统一提示 */
  } finally {
    txt.busy = false
  }
}
const form = ref<api.TaskInput>(blank())
const plan = ref<Plan>(defaultPlan())
const runs = ref<api.TaskRun[]>([])
const mcps = ref<{ id: string; name: string; group: string }[]>([])

function openCreate() {
  ed.task = null
  form.value = blank()
  plan.value = defaultPlan()
  runs.value = []
  ed.open = true
}

async function openEdit(t: api.Task) {
  ed.task = t
  form.value = { ...blank(), ...inputOf(t) }
  notes.value = t.notes ?? ''
  plan.value = scheduleToPlan(t.schedule)
  runs.value = []
  ed.open = true
  try {
    runs.value = await api.taskRuns(t.id)
  } catch {
    /* 已统一提示 */
  }
}

watch(
  () => [ed.open, form.value.workers.join(',')],
  async () => {
    if (!ed.open) return
    const out: { id: string; name: string; group: string }[] = []
    const server = await api.myMcp().catch(() => [] as api.McpServer[])
    out.push(...server.map((m) => ({ id: m.id, name: m.name, group: '服务器' })))
    for (const w of form.value.workers) {
      const l = await api.workerMcp(w).catch(() => [] as api.McpServer[])
      out.push(...l.map((m) => ({ id: m.id, name: m.name, group: workerName(w) })))
    }
    mcps.value = out
  },
)

const modelKey = (m: api.ModelRef) => `${m.provider_id}::${m.model_id}`
const modelSel = computed({
  get: () => (form.value.model.provider_id ? modelKey(form.value.model) : undefined),
  set: (k: string | undefined) => {
    if (!k) return
    const i = k.indexOf('::')
    form.value.model = { provider_id: k.slice(0, i), model_id: k.slice(i + 2) }
  },
})
const modelOptions = computed(() => {
  const map = new Map<string, { label: string; options: { value: string; label: string }[] }>()
  for (const m of chat.models) {
    const g = map.get(m.provider_id) ?? { label: m.provider_name, options: [] }
    g.options.push({ value: modelKey(m), label: m.name || m.model_id })
    map.set(m.provider_id, g)
  }
  return [...map.values()]
})
const workerOptions = computed(() => chat.workers.map((w) => ({ value: w.id, label: w.name + (w.online ? '' : '（离线）') })))

const timeVal = computed({
  get: () => dayjs('2000-01-01 ' + plan.value.time),
  set: (v: Dayjs | null) => {
    if (v) plan.value.time = v.format('HH:mm')
  },
})
const onceVal = computed({
  get: () => dayjs(plan.value.at),
  set: (v: Dayjs | null) => {
    if (v) plan.value.at = v.second(0).millisecond(0).valueOf()
  },
})
// 切到 Cron 时用刚才的计划换算出表达式作为起点
watch(
  () => plan.value.kind,
  (k, old) => {
    if (k !== 'cron' || !old || old === 'cron' || old === 'interval' || old === 'once') return
    const sch = planToSchedule({ ...plan.value, kind: old })
    if (sch.kind === 'cron') plan.value.expr = sch.expr
  },
)
const cronPreview = computed(() => (plan.value.kind === 'cron' ? cronNext(plan.value.expr, 3) : null))

const canSave = computed(() => {
  const p = plan.value
  if (!form.value.name.trim() || !form.value.prompt.trim() || !form.value.model.model_id) return false
  if (p.kind === 'weekly' && !p.days.length) return false
  if (p.kind === 'interval' && !(p.every >= 1)) return false
  if (p.kind === 'cron' && !cronPreview.value) return false
  return true
})

async function save() {
  if (!canSave.value) return
  ed.busy = true
  const body: api.TaskInput = { ...form.value, name: form.value.name.trim(), schedule: planToSchedule(plan.value) }
  try {
    if (ed.task) await api.updateTask(ed.task.id, body)
    else await api.createTask(body)
    toast.success(ed.task ? '已保存' : '已创建')
    ed.open = false
    load()
  } catch {
    /* 已统一提示 */
  } finally {
    ed.busy = false
  }
}

async function runNow() {
  if (!ed.task) return
  ed.running = true
  try {
    const r = await api.runTask(ed.task.id)
    ed.open = false
    router.push('/c/' + r.session_id)
  } catch {
    /* 已统一提示 */
  } finally {
    ed.running = false
  }
}

async function remove() {
  if (!ed.task) return
  if (!(await confirm({ title: `删除定时任务「${ed.task.name}」？`, content: '已经产生的会话不会删除。', okText: '删除', danger: true }))) return
  try {
    await api.deleteTask(ed.task.id)
    toast.success('已删除')
    ed.open = false
    load()
  } catch {
    /* 已统一提示 */
  }
}

const STATUS: Record<string, string> = { running: '运行中', success: '成功', failed: '失败', skipped: '跳过', cancelled: '已停止' }

function toggleDay(d: number) {
  const s = new Set(plan.value.days)
  if (s.has(d)) s.delete(d)
  else s.add(d)
  plan.value.days = [...s]
}
</script>

<template>
  <div class="cpage">
    <PageHeader title="定时任务">
      <a-button type="primary" @click="openCreate"><Plus :size="15" /><span>新建</span></a-button>
    </PageHeader>
    <div class="scroll">
      <div class="list">
        <div v-if="loading && !list.length" class="empty"><a-spin /></div>
        <div v-else-if="!list.length" class="empty">
          <CalendarClock :size="36" :stroke-width="1.4" />
          <div>还没有定时任务</div>
          <a-button @click="openCreate">新建定时任务</a-button>
        </div>
        <div v-for="t in list" :key="t.id" class="card" :class="{ off: !t.enabled }" role="button" tabindex="0" @click="openEdit(t)" @keydown.enter="openEdit(t)">
          <div class="c-main">
            <div class="c-name">{{ t.name }}</div>
            <div class="c-sched"><Clock :size="13" />{{ describeSchedule(t.schedule) }}</div>
            <div class="c-meta">
              <span v-if="t.workers.length" class="c-w"><Monitor :size="12" />{{ t.workers.map(workerName).join('、') }}</span>
              <span v-if="t.enabled && t.next_run_at">下次 {{ timeFull(t.next_run_at) }}</span>
              <span v-else-if="!t.enabled">已停用</span>
              <span v-if="t.last_run" class="c-last" :class="t.last_run.status">
                <CircleCheck v-if="t.last_run.status === 'success'" :size="13" />
                <CircleX v-else-if="t.last_run.status === 'failed'" :size="13" />
                <MinusCircle v-else :size="13" />
                上次{{ STATUS[t.last_run.status] ?? t.last_run.status }} · {{ timeLabel(t.last_run.started_at) }}
              </span>
            </div>
          </div>
          <a-switch :checked="t.enabled" size="small" @click.stop @change="(v: unknown) => toggleEnabled(t, !!v)" />
        </div>
      </div>
    </div>

    <a-drawer v-model:open="ed.open" :title="ed.task ? '编辑定时任务' : '新建定时任务'" :size="ui.compact ? '100%' : 560" destroy-on-hidden>
      <a-form layout="vertical">
        <a-form-item label="名字" required>
          <a-input v-model:value="form.name" :maxlength="60" placeholder="例如 每日巡检" />
        </a-form-item>
        <a-form-item v-if="!ed.task" label="提示词" required>
          <a-textarea v-model:value="form.prompt" :auto-size="{ minRows: 3, maxRows: 10 }" placeholder="到点时发给模型的话" />
        </a-form-item>
        <div v-else class="sec">
          <div class="sec-head">
            <span class="sec-t">提示词</span>
            <a-button size="small" type="text" class="sec-btn" @click="openText('prompt')"><Pencil :size="13" /><span>编辑</span></a-button>
          </div>
          <FoldText :text="form.prompt" />
        </div>
        <a-form-item label="计划">
          <a-segmented v-model:value="plan.kind" :options="KINDS" block class="seg" />
          <div class="plan">
            <template v-if="plan.kind === 'daily'">
              <a-time-picker v-model:value="timeVal" format="HH:mm" :allow-clear="false" />
            </template>
            <template v-else-if="plan.kind === 'weekly'">
              <div class="days">
                <button v-for="d in [1, 2, 3, 4, 5, 6, 0]" :key="d" type="button" class="day" :class="{ on: plan.days.includes(d) }" @click="toggleDay(d)">{{ WEEKDAYS[d] }}</button>
              </div>
              <a-time-picker v-model:value="timeVal" format="HH:mm" :allow-clear="false" />
            </template>
            <template v-else-if="plan.kind === 'hourly'">
              <span class="pl">每小时的第</span>
              <a-input-number v-model:value="plan.minute" :min="0" :max="59" :precision="0" />
              <span class="pl">分</span>
            </template>
            <template v-else-if="plan.kind === 'interval'">
              <span class="pl">每</span>
              <a-input-number v-model:value="plan.every" :min="1" :max="100000" :precision="0" />
              <span class="pl">分钟</span>
            </template>
            <template v-else-if="plan.kind === 'cron'">
              <a-input v-model:value="plan.expr" class="mono" placeholder="分 时 日 月 周，例如 0 9 * * 1-5" :status="cronPreview ? undefined : 'error'" />
              <div class="cron-next">
                <template v-if="cronPreview?.length">接下来：{{ cronPreview.map((t) => timeFull(t)).join('、') }}</template>
                <template v-else-if="cronPreview">一年内不会执行</template>
                <template v-else>表达式不对（5 段：分 时 日 月 周）</template>
              </div>
            </template>
            <template v-else>
              <a-date-picker v-model:value="onceVal" show-time :format="'YYYY-MM-DD HH:mm'" :allow-clear="false" />
            </template>
          </div>
        </a-form-item>
        <div class="two">
          <a-form-item label="模型">
            <a-select v-model:value="modelSel" :options="modelOptions" placeholder="选择模型" />
          </a-form-item>
          <a-form-item label="权限档位">
            <a-select v-model:value="form.permission" :options="PERMISSIONS" />
          </a-form-item>
        </div>
        <a-form-item>
          <template #label>引用的 Worker <InfoTip text="可以不选（纯聊天任务）。" /></template>
          <a-select v-model:value="form.workers" mode="multiple" :options="workerOptions" placeholder="不引用" />
        </a-form-item>
        <a-form-item v-if="mcps.length" label="MCP">
          <div class="mcps">
            <label v-for="m in mcps" :key="m.id" class="mcp">
              <a-switch
                size="small"
                :checked="!form.disabled_mcp.includes(m.id)"
                @change="(v: unknown) => (form.disabled_mcp = v ? form.disabled_mcp.filter((x) => x !== m.id) : [...form.disabled_mcp, m.id])"
              />
              <span>{{ m.name }}</span>
              <span class="mg">{{ m.group }}</span>
            </label>
          </div>
        </a-form-item>
        <div class="two">
          <a-form-item>
            <template #label>错过时 <InfoTip text="服务器停机期间错过的执行，上线后补跑一次还是跳过。" /></template>
            <a-radio-group v-model:value="form.missed" option-type="button">
              <a-radio-button value="catch_up">补跑</a-radio-button>
              <a-radio-button value="skip">跳过</a-radio-button>
            </a-radio-group>
          </a-form-item>
          <a-form-item label="会话">
            <a-radio-group v-model:value="form.reuse_session" option-type="button">
              <a-radio-button :value="false">每次新开</a-radio-button>
              <a-radio-button :value="true">沿用同一个</a-radio-button>
            </a-radio-group>
          </a-form-item>
        </div>
        <a-form-item label="通知">
          <div class="sws">
            <label class="sw"><a-switch v-model:checked="form.notify.on_success" size="small" />成功时</label>
            <label class="sw"><a-switch v-model:checked="form.notify.on_failure" size="small" />失败时</label>
            <label class="sw"><a-switch v-model:checked="form.enabled" size="small" />启用</label>
          </div>
        </a-form-item>

        <template v-if="ed.task">
          <div class="sec sec-top">
            <div class="sec-head">
              <span class="sec-t">任务笔记 <InfoTip text="每次执行时 AI 会读到这里，也会把需要记住的东西写进来。" /></span>
              <a-button size="small" type="text" class="sec-btn" @click="openText('notes')"><Pencil :size="13" /><span>编辑</span></a-button>
            </div>
            <FoldText :text="notes" empty="还没有笔记" />
          </div>
          <div class="sec sec-top">
            <div class="sec-head">
              <span class="sec-t">数据存储 <InfoTip text="任务执行时 AI 按表保存的结构化数据。" /></span>
            </div>
            <TaskData :task-id="ed.task.id" :tables="ed.task.tables" />
          </div>
        </template>

        <div v-if="ed.task" class="runs">
          <div class="runs-t">执行记录</div>
          <div v-if="!runs.length" class="muted">还没有执行过</div>
          <button v-for="r in runs" :key="r.id" type="button" class="run" :disabled="!r.session_id" @click="r.session_id && ((ed.open = false), router.push('/c/' + r.session_id))">
            <span class="r-st" :class="r.status">{{ STATUS[r.status] ?? r.status }}</span>
            <span class="r-time">{{ timeFull(r.started_at) }}</span>
            <span class="r-sum">{{ stripMarkdown(r.error || r.summary).replace(/\s*\n+\s*/g, ' ') }}</span>
          </button>
        </div>
      </a-form>
      <a-drawer
        v-model:open="txt.open"
        :title="txt.kind === 'prompt' ? '编辑提示词' : '编辑任务笔记'"
        :size="ui.compact ? '100%' : 620"
        destroy-on-hidden
      >
        <a-textarea
          v-model:value="txt.value"
          class="txt-area"
          :maxlength="txt.kind === 'notes' ? 20000 : undefined"
          :show-count="txt.kind === 'notes'"
          :placeholder="txt.kind === 'prompt' ? '到点时发给模型的话' : '写给这个任务的长期笔记'"
          autofocus
        />
        <template #footer>
          <div class="foot">
            <div class="sp" />
            <a-button @click="txt.open = false">取消</a-button>
            <a-button type="primary" :loading="txt.busy" :disabled="txt.kind === 'prompt' && !txt.value.trim()" @click="doneText">{{ txt.kind === 'prompt' ? '完成' : '保存' }}</a-button>
          </div>
        </template>
      </a-drawer>
      <template #footer>
        <div class="foot">
          <template v-if="ed.task">
            <a-button :loading="ed.running" @click="runNow"><Play :size="14" /><span>立即执行一次</span></a-button>
            <a-button danger @click="remove">删除</a-button>
          </template>
          <div class="sp" />
          <a-button @click="ed.open = false">取消</a-button>
          <a-button type="primary" :loading="ed.busy" :disabled="!canSave" @click="save">{{ ed.task ? '保存' : '创建' }}</a-button>
        </div>
      </template>
    </a-drawer>
  </div>
</template>

<style scoped>
.cpage {
  display: flex;
  flex-direction: column;
  height: 100%;
  min-height: 0;
}
.scroll {
  flex: 1;
  min-height: 0;
  overflow-y: auto;
}
.list {
  max-width: 820px;
  margin: 0 auto;
  padding: 16px;
}
.empty {
  display: flex;
  flex-direction: column;
  align-items: center;
  gap: 12px;
  padding: 80px 0;
  color: var(--lm-text-3);
}
.card {
  display: flex;
  align-items: center;
  gap: 14px;
  padding: 14px 16px;
  margin-bottom: 8px;
  border: 1px solid var(--lm-border);
  border-radius: 12px;
  background: var(--ch-main);
  cursor: pointer;
  outline: none;
}
.card:hover,
.card:focus-visible {
  background: var(--ch-hover);
}
.card.off .c-name {
  color: var(--lm-text-2);
}
.c-main {
  flex: 1;
  min-width: 0;
  display: flex;
  flex-direction: column;
  gap: 4px;
}
.c-name {
  font-size: 14.5px;
  font-weight: 600;
}
.c-sched {
  display: inline-flex;
  align-items: center;
  gap: 5px;
  font-size: 13px;
  color: var(--lm-text);
}
.c-meta {
  display: flex;
  flex-wrap: wrap;
  gap: 4px 14px;
  font-size: 12px;
  color: var(--lm-text-3);
}
.c-w,
.c-last {
  display: inline-flex;
  align-items: center;
  gap: 4px;
}
.c-last.success {
  color: var(--lm-success);
}
.c-last.failed {
  color: var(--lm-danger);
}
.seg {
  margin-bottom: 12px;
}
.plan {
  display: flex;
  align-items: center;
  flex-wrap: wrap;
  gap: 10px;
}
.pl {
  color: var(--lm-text-2);
}
.days {
  display: flex;
  gap: 6px;
  flex-wrap: wrap;
}
.day {
  height: 30px;
  padding: 0 10px;
  border: 1px solid var(--lm-border);
  border-radius: 8px;
  background: transparent;
  color: var(--lm-text-2);
  cursor: pointer;
}
.day.on {
  border-color: var(--lm-accent);
  background: var(--lm-accent-bg);
  color: var(--lm-text);
}
.mono {
  font-family: var(--lm-mono);
}
.cron-next {
  width: 100%;
  font-size: 12.5px;
  color: var(--lm-text-2);
}
.two {
  display: grid;
  grid-template-columns: 1fr 1fr;
  gap: 12px;
}
.mcps {
  display: flex;
  flex-direction: column;
  gap: 8px;
}
.mcp,
.sw {
  display: inline-flex;
  align-items: center;
  gap: 8px;
  cursor: pointer;
}
.mg {
  font-size: 12px;
  color: var(--lm-text-3);
}
.sws {
  display: flex;
  flex-wrap: wrap;
  gap: 20px;
}
.runs {
  border-top: 1px solid var(--lm-border);
  padding-top: 14px;
  margin-top: 22px;
}
.sec {
  margin-bottom: 24px;
}
.sec-top {
  border-top: 1px solid var(--lm-border);
  padding-top: 14px;
  margin-bottom: 0;
}
.sec-top + .sec-top {
  margin-top: 22px;
}
.sec-head {
  display: flex;
  align-items: center;
  justify-content: space-between;
  min-height: 28px;
  margin-bottom: 8px;
}
.sec-t {
  display: inline-flex;
  align-items: center;
  gap: 4px;
  font-weight: 600;
}
.sec > .sec-head .sec-t {
  font-weight: 400;
}
.sec-top > .sec-head .sec-t {
  font-weight: 600;
}
.sec-btn {
  display: inline-flex;
  align-items: center;
  gap: 4px;
  color: var(--lm-text-2);
}
.txt-area {
  height: 100%;
}
.txt-area :deep(textarea) {
  min-height: calc(100vh - 220px) !important;
  font-size: 13.5px;
  line-height: 1.65;
  resize: none;
}
.runs-t {
  font-weight: 600;
  margin-bottom: 8px;
}
.muted {
  color: var(--lm-text-3);
  font-size: 13px;
}
.run {
  display: flex;
  align-items: baseline;
  gap: 10px;
  width: 100%;
  padding: 7px 8px;
  border: 0;
  border-radius: 8px;
  background: transparent;
  color: var(--lm-text);
  text-align: left;
  cursor: pointer;
  font-size: 13px;
}
.run:hover:not(:disabled) {
  background: var(--ch-hover);
}
.run:disabled {
  cursor: default;
}
.r-st {
  flex: none;
  width: 44px;
  font-weight: 600;
}
.r-st.success {
  color: var(--lm-success);
}
.r-st.failed {
  color: var(--lm-danger);
}
.r-time {
  flex: none;
  color: var(--lm-text-2);
}
.r-sum {
  flex: 1;
  min-width: 0;
  color: var(--lm-text-3);
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
}
.foot {
  display: flex;
  align-items: center;
  gap: 8px;
  flex-wrap: wrap;
}
.sp {
  flex: 1;
}
@media (max-width: 600px) {
  .two {
    grid-template-columns: 1fr;
    gap: 0;
  }
}
</style>
