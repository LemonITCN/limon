<script setup lang="ts">
import { computed, nextTick, onBeforeUnmount, onMounted, ref, watch } from 'vue'
import { useRoute, useRouter } from 'vue-router'
import { EyeOff, Menu as MenuIcon, Monitor, PanelLeftOpen, Plus, SlidersHorizontal, SquarePen, X } from 'lucide-vue-next'
import AgentBadge from '@/components/AgentBadge.vue'
import InfoTip from '@/components/InfoTip.vue'
import { isDark } from '@/stores/prefs'
import Mascot from './Mascot.vue'
import Composer from './Composer.vue'
import ModelPicker from './ModelPicker.vue'
import WorkerPicker from './WorkerPicker.vue'
import SessionSettings from './SessionSettings.vue'
import FileBrowser from './FileBrowser.vue'
import * as api from '../api'
import { createSessionCtl } from '../session'
import { chat, onReconnect, onSessionChanged, onSessionDeleted, onSessionEvent } from '../store'
import { askRename } from '../actions'
import { openSide, ui } from '../ui'

const route = useRoute()
const router = useRouter()
const ctl = createSessionCtl()
const s = ctl.s
const frame = ref<HTMLIFrameElement | null>(null)
const composer = ref<InstanceType<typeof Composer> | null>(null)
const settingsOpen = ref(false)
const browseOpen = ref(false)
const dragging = ref(0)

ctl.onCreated = (id) => router.replace('/c/' + id)
ctl.onOpen = (id) => router.push('/c/' + id)

// ---------- 路由 → 打开会话 ----------
// ?agent=<id>（设置里「开新会话」）：用这个智能体开新会话；?worker=<id>（Worker 详情「用这台电脑开新会话」）：引用这台电脑开新会话。
// 之后把地址换回 /
let initialized = false
let skipNext = false
watch(
  () => [route.name, route.params.id, route.query.agent, route.query.worker] as const,
  ([name, id, agent, worker]) => {
    if (name === 'chat-session' && typeof id === 'string') {
      ctl.openSession(id)
    } else if (name === 'chat-new') {
      const a = typeof agent === 'string' ? agent : null
      const w = typeof worker === 'string' ? worker : null
      if (a || w) {
        ctl.openNew(a)
        if (w && ctl.computerAllowed.value) ctl.setWorkers([w])
        skipNext = true
        router.replace('/')
      } else if (skipNext) {
        skipNext = false
      } else if (s.session || !initialized) {
        ctl.openNew(null)
      }
      initialized = true
      nextTick(() => composer.value?.focus())
    }
  },
  { immediate: true },
)

// ---------- 渲染器 ----------
onMounted(() => {
  if (frame.value) ctl.bridge.attach(frame.value)
})
onBeforeUnmount(() => ctl.bridge.detach())
watch([isDark, () => ui.compact], () => ctl.theme())
watch(
  () => chat.workers.map((w) => w.id + w.name).join('|'),
  () => ctl.pushWorkers(),
)
watch(
  () => chat.agents,
  () => ctl.pushAssistant(),
)

// ---------- 事件流 ----------
const offs = [
  onSessionEvent(ctl.handleEvent),
  onSessionChanged(ctl.sessionChanged),
  onSessionDeleted((id) => {
    if (s.session?.id === id) router.replace('/')
  }),
  onReconnect(() => ctl.reload()),
]
onBeforeUnmount(() => offs.forEach((f) => f()))

// ---------- 空白页 ----------
const showEmpty = computed(() => !s.session && s.empty)
const greeting = computed(() => {
  const a = ctl.agent.value
  if (a) return a.greeting || a.name
  return s.workers.length ? '让 Worker 帮你做点什么' : '有什么可以帮你？'
})
const examples = computed(() => {
  const a = ctl.agent.value
  if (a?.examples?.length) return a.examples.slice(0, 6)
  return s.workers.length
    ? ['看看这台电脑的磁盘空间', '截个屏告诉我屏幕上有什么', '整理下载文件夹']
    : ['用通俗的话解释一下什么是 TLS 证书指纹', '帮我写一封简短的请假邮件', '用 Python 写一个批量重命名文件的脚本']
})
function useExample(t: string) {
  s.text = t
  nextTick(() => composer.value?.focus())
}

// ---------- 顶栏 ----------
const workerChips = computed(() => s.workers.map((id) => chat.workers.find((w) => w.id === id) ?? ({ id, name: 'Worker', online: false } as api.WorkerInfo)))

function rename() {
  if (s.session) askRename(s.session)
}

// ---------- 拖放 ----------
function onDragEnter(e: DragEvent) {
  if (!e.dataTransfer?.types.includes('Files')) return
  e.preventDefault()
  dragging.value++
}
function onDragLeave() {
  dragging.value = Math.max(0, dragging.value - 1)
}
function onDrop(e: DragEvent) {
  e.preventDefault()
  dragging.value = 0
  if (e.dataTransfer?.files.length) ctl.addFiles(e.dataTransfer.files)
}
</script>

<template>
  <div class="pane" @dragenter="onDragEnter" @dragover.prevent @dragleave="onDragLeave" @drop="onDrop">
    <header class="top">
      <template v-if="ui.narrow">
        <button type="button" class="ib" aria-label="会话列表" @click="openSide"><MenuIcon :size="19" /></button>
      </template>
      <template v-else-if="ui.sideCollapsed">
        <a-tooltip title="展开侧栏"><button type="button" class="ib" aria-label="展开侧栏" @click="openSide"><PanelLeftOpen :size="18" /></button></a-tooltip>
        <a-tooltip title="新会话"><button type="button" class="ib" aria-label="新会话" @click="router.push('/')"><SquarePen :size="17" /></button></a-tooltip>
      </template>

      <div class="title-wrap">
        <AgentBadge v-if="ctl.agent.value" :icon="ctl.agent.value.icon" :color="ctl.agent.value.color" :size="22" />
        <Mascot v-else-if="s.session" :size="22" />
        <button type="button" class="title" :disabled="!s.session" :title="s.session ? '重命名' : ''" @click="rename">{{ ctl.title.value }}</button>
      </div>

      <div class="spacer" />

      <template v-if="!ui.narrow">
        <ModelPicker :model="s.model" :effort="s.reasoningEffort" @select="ctl.setModel" @effort="ctl.setReasoningEffort" />
        <template v-if="ctl.computerAllowed.value">
          <span v-for="w in workerChips" :key="w.id" class="wchip" :class="{ off: !w.online }" :title="w.online ? w.name : w.name + '（离线）'">
            <Monitor :size="13" />
            <span class="wn">{{ w.name }}</span>
            <span v-if="!w.online" class="woff">离线</span>
            <span v-else class="wdot" />
            <button type="button" class="wx" aria-label="取消引用" @click="ctl.toggleWorker(w.id)"><X :size="12" /></button>
          </span>
          <WorkerPicker :selected="s.workers" @toggle="ctl.toggleWorker">
            <button type="button" class="wadd" :class="{ only: !s.workers.length }"><Plus :size="14" /><span>Worker</span></button>
          </WorkerPicker>
        </template>
      </template>
      <template v-else-if="s.session">
        <a-tooltip title="新会话"><button type="button" class="ib" aria-label="新会话" @click="router.push('/')"><SquarePen :size="18" /></button></a-tooltip>
      </template>
      <a-tooltip title="会话设置">
        <button type="button" class="ib" aria-label="会话设置" @click="settingsOpen = true"><SlidersHorizontal :size="18" /></button>
      </a-tooltip>
    </header>

    <div class="body">
      <iframe ref="frame" src="/renderer.html" class="frame" title="对话" />

      <div v-if="showEmpty" class="empty">
        <div class="empty-inner">
          <div v-if="chat.agents.length" class="agents">
            <button type="button" class="agent-card" :class="{ on: !s.agentId }" @click="ctl.selectAgent(null)">
              <Mascot :size="30" />
              <span class="ac-text">
                <span class="ac-name">Limon</span>
                <span class="ac-desc">默认智能体</span>
              </span>
            </button>
            <button v-for="a in chat.agents" :key="a.id" type="button" class="agent-card" :class="{ on: s.agentId === a.id }" @click="ctl.selectAgent(a)">
              <AgentBadge :icon="a.icon" :color="a.color" :size="30" />
              <span class="ac-text">
                <span class="ac-name">{{ a.name }}<span v-if="a.scope === 'global'" class="sys">系统</span></span>
                <span class="ac-desc">{{ a.description || ' ' }}</span>
              </span>
            </button>
          </div>

          <div class="hero">
            <AgentBadge v-if="ctl.agent.value" :icon="ctl.agent.value.icon" :color="ctl.agent.value.color" :size="56" />
            <Mascot v-else :size="ui.compact ? 104 : 128" class="hero-mascot" />
            <div class="greeting">{{ greeting }}</div>
          </div>

          <div class="examples">
            <button v-for="t in examples" :key="t" type="button" class="ex" @click="useExample(t)">{{ t }}</button>
          </div>

          <div class="incog">
            <label class="incog-sw" :class="{ on: ctl.incognito.value }">
              <EyeOff :size="14" />
              <span>无痕</span>
              <a-switch size="small" :checked="ctl.incognito.value" :disabled="!!ctl.agent.value && !ctl.agent.value.capabilities.memory" @change="(v: unknown) => ctl.setIncognito(!!v)" />
            </label>
            <InfoTip text="无痕会话不读取你的记忆，也不会把这次对话的内容写进记忆。" />
          </div>
        </div>
      </div>

      <div v-if="dragging" class="drop">松开添加附件</div>
    </div>

    <Composer ref="composer" :ctl="ctl" @browse="browseOpen = true" />

    <SessionSettings v-model:open="settingsOpen" :ctl="ctl" />
    <FileBrowser v-model:open="browseOpen" :preferred="s.workers" @pick="ctl.addRefs" />
  </div>
</template>

<style scoped>
.pane {
  position: relative;
  display: flex;
  flex-direction: column;
  height: 100%;
  min-width: 0;
  background: var(--ch-main);
}
.top {
  display: flex;
  align-items: center;
  gap: 6px;
  height: 54px;
  padding: 0 12px;
  flex: none;
  border-bottom: 1px solid transparent;
}
.ib {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  width: 34px;
  height: 34px;
  border: 0;
  border-radius: 8px;
  background: transparent;
  color: var(--lm-text-2);
  cursor: pointer;
  flex: none;
}
.ib:hover {
  background: var(--ch-hover);
  color: var(--lm-text);
}
.title-wrap {
  display: flex;
  align-items: center;
  gap: 8px;
  min-width: 0;
  padding-left: 4px;
}
.title {
  min-width: 0;
  border: 0;
  background: transparent;
  color: var(--lm-text);
  font-size: 15px;
  font-weight: 600;
  padding: 4px 6px;
  border-radius: 7px;
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
  cursor: pointer;
}
.title:hover:not(:disabled) {
  background: var(--ch-hover);
}
.title:disabled {
  cursor: default;
}
.spacer {
  flex: 1;
}
.wchip {
  position: relative;
  display: inline-flex;
  align-items: center;
  gap: 5px;
  height: 28px;
  max-width: 160px;
  padding: 0 8px;
  border: 1px solid var(--lm-border);
  border-radius: 14px;
  font-size: 12.5px;
  color: var(--lm-text);
}
.wchip.off {
  color: var(--lm-text-3);
}
.wn {
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
}
.wdot {
  width: 6px;
  height: 6px;
  border-radius: 50%;
  background: var(--lm-success);
  flex: none;
}
.woff {
  font-size: 11px;
}
.wx {
  display: none;
  position: absolute;
  right: 3px;
  align-items: center;
  justify-content: center;
  width: 20px;
  height: 20px;
  border: 0;
  border-radius: 50%;
  background: var(--lm-surface-2);
  color: var(--lm-text-2);
  cursor: pointer;
}
.wchip:hover .wx {
  display: inline-flex;
}
.wadd {
  display: inline-flex;
  align-items: center;
  gap: 3px;
  height: 28px;
  padding: 0 9px 0 7px;
  border: 1px dashed var(--lm-border);
  border-radius: 14px;
  background: transparent;
  color: var(--lm-text-2);
  font-size: 12.5px;
  cursor: pointer;
}
.wadd:hover {
  color: var(--lm-text);
  border-color: var(--lm-text-3);
}
.body {
  position: relative;
  flex: 1;
  min-height: 0;
}
.frame {
  display: block;
  width: 100%;
  height: 100%;
  border: 0;
  background: var(--ch-main);
}
.empty {
  position: absolute;
  inset: 0;
  overflow-y: auto;
  background: var(--ch-main);
  display: flex;
  justify-content: center;
}
.empty-inner {
  width: 100%;
  max-width: 760px;
  padding: 20px 20px 24px;
  display: flex;
  flex-direction: column;
  align-items: center;
}
.agents {
  display: flex;
  gap: 8px;
  width: 100%;
  overflow-x: auto;
  padding: 2px 2px 8px;
  scrollbar-width: thin;
}
.agent-card {
  display: flex;
  align-items: center;
  gap: 10px;
  flex: none;
  width: 196px;
  padding: 10px 12px;
  border: 1px solid var(--lm-border);
  border-radius: 12px;
  background: var(--ch-main);
  color: var(--lm-text);
  text-align: left;
  cursor: pointer;
}
.agent-card:hover {
  border-color: var(--lm-text-3);
}
.agent-card.on {
  border-color: var(--lm-accent);
  background: var(--lm-accent-bg);
}
.ac-text {
  display: flex;
  flex-direction: column;
  min-width: 0;
}
.ac-name {
  display: flex;
  align-items: center;
  gap: 6px;
  font-size: 13.5px;
  font-weight: 600;
  white-space: nowrap;
}
.sys {
  font-size: 10.5px;
  font-weight: 500;
  padding: 0 5px;
  border-radius: 4px;
  background: var(--lm-neutral-bg);
  color: var(--lm-text-2);
  line-height: 16px;
}
.ac-desc {
  font-size: 12px;
  color: var(--lm-text-3);
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
}
.hero {
  display: flex;
  flex-direction: column;
  align-items: center;
  gap: 14px;
  margin: auto 0 22px;
  padding-top: 24px;
}
.greeting {
  font-size: 24px;
  font-weight: 650;
  letter-spacing: -0.01em;
  text-align: center;
  white-space: pre-line;
}
.examples {
  display: flex;
  flex-wrap: wrap;
  justify-content: center;
  gap: 8px;
  max-width: 640px;
}
.ex {
  padding: 9px 14px;
  border: 1px solid var(--lm-border);
  border-radius: 12px;
  background: var(--ch-main);
  color: var(--lm-text-2);
  font-size: 13.5px;
  text-align: left;
  cursor: pointer;
}
.ex:hover {
  color: var(--lm-text);
  background: var(--ch-hover);
}
.incog {
  display: flex;
  align-items: center;
  gap: 2px;
  margin: 22px 0 auto;
}
.incog-sw {
  display: inline-flex;
  align-items: center;
  gap: 6px;
  font-size: 13px;
  color: var(--lm-text-2);
  cursor: pointer;
}
.incog-sw.on {
  color: var(--lm-text);
}
.drop {
  position: absolute;
  inset: 8px;
  z-index: 10;
  display: flex;
  align-items: center;
  justify-content: center;
  border: 2px dashed var(--lm-accent);
  border-radius: 14px;
  background: color-mix(in srgb, var(--lm-accent) 8%, var(--ch-main));
  font-size: 15px;
  pointer-events: none;
  animation: drop-in 0.16s ease-out;
}
@keyframes drop-in {
  from {
    opacity: 0;
    transform: scale(0.99);
  }
}
@media (prefers-reduced-motion: reduce) {
  .drop {
    animation: none;
  }
}
@media (max-width: 600px) {
  .top {
    padding: 0 6px;
  }
  .greeting {
    font-size: 20px;
  }
  .agent-card {
    width: 170px;
  }
}
</style>
