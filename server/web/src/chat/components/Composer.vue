<script setup lang="ts">
import { computed, h, nextTick, ref, watch, type Component } from 'vue'
import { ArrowUp, Check, ListEnd, File as FileIcon, FileText, Folder, FolderOpen, HardDriveDownload, Image as ImageIcon, Monitor, Plus, Square, Upload, X } from 'lucide-vue-next'
import InfoTip from '@/components/InfoTip.vue'
import type { SessionCtl } from '../session'
import { chat, chatPrefs, workerName } from '../store'
import { bytes, isMac } from '../util'
import { ui } from '../ui'

const props = defineProps<{ ctl: SessionCtl }>()
const emit = defineEmits<{ browse: [] }>()
const ctl = props.ctl
const s = ctl.s

const fileInput = ref<HTMLInputElement | null>(null)
const ta = ref<{ focus: () => void; $el?: HTMLElement } | null>(null)

const modKey = isMac ? '⌘' : 'Ctrl+'
const placeholder = computed(() => {
  if (!s.busy) return `给 ${ctl.agent.value?.name || 'Limon'} 发消息`
  // AI 工作中：发送是插话，排队要另外选（手机宽度没有快捷键，说长按）
  if (ui.compact) return 'AI 工作中：点发送插话，长按发送可排队'
  return chatPrefs.sendKey === 'mod' ? `AI 工作中：${modKey}Enter 插话，${modKey}Shift+Enter 排队` : `AI 工作中：Enter 插话，${modKey}Enter 排队`
})
const hasContent = computed(() => !!(s.text.trim() || s.files.length || s.refs.length))

// 发送按钮长按（手机）/ 右键（电脑）：选插话还是排队
const sendMenuOpen = ref(false)
let pressTimer: ReturnType<typeof setTimeout> | undefined
let longPressed = false
function pressStart() {
  if (!s.busy) return
  longPressed = false
  pressTimer = setTimeout(() => {
    longPressed = true
    sendMenuOpen.value = true
  }, 450)
}
function pressEnd() {
  clearTimeout(pressTimer)
}
const sendMenu = computed(() => ({
  items: [
    { key: 'steer', icon: icon(ArrowUp), label: '插话' },
    { key: 'queue', icon: icon(ListEnd), label: '完成后再发（排队）' },
  ],
  onClick: (info: { key: string | number }) => {
    sendMenuOpen.value = false
    submit(info.key === 'queue')
  },
}))
function onSendClick() {
  // 长按已经弹了菜单：这次松手不算点击
  if (longPressed) {
    longPressed = false
    return
  }
  submit()
}
const canBrowse = computed(() => ctl.computerAllowed.value && chat.workers.some((w) => w.online))

const icon = (c: Component) => () => h(c, { size: 15, strokeWidth: 1.8 })
const plusMenu = computed(() => ({
  items: [
    { key: 'upload', icon: icon(Upload), label: '上传文件' },
    ...(canBrowse.value ? [{ key: 'browse', icon: icon(FolderOpen), label: '从电脑选择' }] : []),
  ],
  onClick: (info: { key: string | number }) => {
    if (info.key === 'upload') fileInput.value?.click()
    else if (info.key === 'browse') emit('browse')
  },
}))

function onPick(e: Event) {
  const el = e.target as HTMLInputElement
  if (el.files?.length) ctl.addFiles(el.files)
  el.value = ''
}

function onPaste(e: ClipboardEvent) {
  const files = Array.from(e.clipboardData?.files ?? [])
  if (files.length) {
    e.preventDefault()
    ctl.addFiles(files.map((f, i) => (f.name && f.name !== 'image.png' ? f : new File([f], i ? `粘贴的图片-${i + 1}.png` : '粘贴的图片.png', { type: f.type }))))
  }
}

// ---------- 输入提示：开头的 / 选 Skill，任意位置的 @ 选 Worker ----------
interface Suggest {
  key: string
  name: string
  desc: string
  /** Worker：在线、已引用 */
  online?: boolean
  added?: boolean
  pick: () => void
}

/** 光标位置（@ 提示要看光标前面的文字） */
const caret = ref(0)
const root = ref<HTMLElement | null>(null)
function textEl(): HTMLTextAreaElement | null {
  return root.value?.querySelector('textarea') ?? null
}
function syncCaret() {
  caret.value = textEl()?.selectionStart ?? s.text.length
}
watch(
  () => s.text,
  () => nextTick(syncCaret),
)

/** 被 Esc 关掉的提示（同一段文字不再弹） */
const dismissed = ref('')

const suggest = computed<{ title: string; items: Suggest[] } | null>(() => {
  const slash = s.text.match(/^\/([\w-]*)$/)
  if (slash) {
    const k = slash[1].toLowerCase()
    const items = chat.skills
      .filter((x) => x.enabled && (x.name.includes(k) || (x.title || '').toLowerCase().includes(k)))
      .slice(0, 8)
      .map((x) => ({ key: x.id, name: '/' + x.name, desc: x.title || x.description, pick: () => pickSlash(x.name) }))
    return items.length && dismissed.value !== s.text ? { title: 'Skills', items } : null
  }
  if (!ctl.computerAllowed.value) return null
  const before = s.text.slice(0, caret.value)
  const at = before.match(/(?:^|\s)@([^\s@]*)$/)
  if (!at || dismissed.value === before) return null
  const q = at[1].toLowerCase()
  const start = caret.value - at[1].length - 1
  const items = chat.workers
    .filter((w) => !q || w.name.toLowerCase().includes(q) || w.hostname.toLowerCase().includes(q))
    .sort((a, b) => Number(b.online) - Number(a.online))
    .slice(0, 8)
    .map((w) => ({ key: w.id, name: w.name, desc: w.hostname, online: w.online, added: s.workers.includes(w.id), pick: () => pickWorker(w.id, start) }))
  return items.length ? { title: '引用 Worker', items } : null
})
const sugIndex = ref(0)
watch(
  () => suggest.value?.items.map((x) => x.key).join(','),
  () => (sugIndex.value = 0),
)

function pickSlash(name: string) {
  s.text = `/${name} `
  nextTick(() => ta.value?.focus())
}

/** 选中 Worker：去掉输入框里的「@关键字」，把这台电脑加入会话引用（与「+ Worker」一样） */
function pickWorker(id: string, start: number) {
  const end = caret.value
  s.text = s.text.slice(0, start) + s.text.slice(end).replace(/^ /, '')
  if (!s.workers.includes(id)) ctl.setWorkers([...s.workers, id])
  nextTick(() => {
    const el = textEl()
    ta.value?.focus()
    el?.setSelectionRange(start, start)
    syncCaret()
  })
}

function onKeydown(e: KeyboardEvent) {
  if (e.isComposing || e.keyCode === 229) return
  const sg = suggest.value
  if (sg) {
    const n = sg.items.length
    if (e.key === 'ArrowDown') {
      e.preventDefault()
      sugIndex.value = (sugIndex.value + 1) % n
      return
    }
    if (e.key === 'ArrowUp') {
      e.preventDefault()
      sugIndex.value = (sugIndex.value - 1 + n) % n
      return
    }
    if (e.key === 'Tab' || (e.key === 'Enter' && !e.shiftKey)) {
      e.preventDefault()
      sg.items[Math.min(sugIndex.value, n - 1)].pick()
      return
    }
    if (e.key === 'Escape') {
      e.preventDefault()
      dismissed.value = s.text.startsWith('/') ? s.text : s.text.slice(0, caret.value)
      return
    }
  }
  if (e.key !== 'Enter') return
  const mod = e.metaKey || e.ctrlKey
  if (chatPrefs.sendKey === 'mod') {
    // Cmd/Ctrl+Enter 发送（AI 工作中是插话），再加 Shift 是排队
    if (!mod) return
    e.preventDefault()
    submit(e.shiftKey)
    return
  }
  if (e.shiftKey || e.altKey || e.isComposing) return
  // Enter 发送（AI 工作中是插话）；Cmd/Ctrl+Enter：AI 工作中排队，空闲时照常发送。手机宽度回车换行
  if (ui.compact && !mod) return
  e.preventDefault()
  submit(mod)
}

async function submit(queue = false) {
  if (!ctl.canSend.value) return
  await ctl.send(queue)
  nextTick(() => ta.value?.focus())
}

function focus() {
  ta.value?.focus()
}
defineExpose({ focus })

function fileIcon(mime: string) {
  if (mime.startsWith('image/')) return ImageIcon
  if (mime.startsWith('text/') || mime.includes('pdf') || mime.includes('document')) return FileText
  return FileIcon
}

function shortPath(p: string) {
  return p.length > 42 ? '…' + p.slice(-40) : p
}

const sendHint = computed(() => (chatPrefs.sendKey === 'mod' ? `${isMac ? '⌘' : 'Ctrl'}+Enter 发送` : 'Enter 发送，Shift+Enter 换行'))
</script>

<template>
  <div ref="root" class="composer">
    <div v-if="s.queued > 0" class="queued">排队中{{ s.queued > 1 ? ' ' + s.queued : '' }}</div>

    <div class="box">
      <div v-if="suggest" class="slash">
        <div class="slash-head">{{ suggest.title }}</div>
        <button v-for="(k, i) in suggest.items" :key="k.key" type="button" class="slash-item" :class="{ on: i === sugIndex }" @mousedown.prevent="k.pick()" @mouseenter="sugIndex = i">
          <template v-if="k.online !== undefined">
            <Monitor :size="14" class="sug-ic" />
            <span class="sug-name">{{ k.name }}</span>
            <span class="sug-st"><span class="sug-dot" :class="{ on: k.online }" />{{ k.online ? '在线' : '离线' }}</span>
            <span class="slash-desc">{{ k.desc }}</span>
            <span v-if="k.added" class="sug-added"><Check :size="13" />已引用</span>
          </template>
          <template v-else>
            <span class="slash-name">{{ k.name }}</span>
            <span class="slash-desc">{{ k.desc }}</span>
          </template>
        </button>
      </div>

      <div v-if="s.files.length || s.refs.length" class="top-area">
      <div v-if="s.files.length || s.refs.length" class="chips">
        <div v-for="f in s.files" :key="f.key" class="chip file" :class="{ failed: f.state === 'failed' }" :title="f.state === 'failed' ? f.error : f.name">
          <img v-if="f.preview" :src="f.preview" class="thumb" alt="" />
          <span v-else class="ficon"><component :is="fileIcon(f.mime)" :size="16" /></span>
          <span class="cinfo">
            <span class="cname">{{ f.name }}</span>
            <span class="csub">{{ f.state === 'failed' ? '上传失败' : f.state === 'uploading' ? Math.round(f.progress * 100) + '%' : bytes(f.size) }}</span>
          </span>
          <span v-if="f.state === 'uploading'" class="bar"><span :style="{ width: Math.round(f.progress * 100) + '%' }" /></span>
          <button type="button" class="cx" aria-label="移除" @click="ctl.removeFile(f)"><X :size="13" /></button>
        </div>
        <div v-for="r in s.refs" :key="r.worker_id + r.path" class="chip ref" :title="workerName(r.worker_id) + '：' + r.path">
          <span class="ficon"><component :is="r.is_dir ? Folder : FileIcon" :size="15" /></span>
          <span class="cinfo">
            <span class="cname">{{ shortPath(r.path) }}</span>
            <span class="csub">{{ workerName(r.worker_id) }}</span>
          </span>
          <button type="button" class="cx" aria-label="移除" @click="ctl.removeRef(r)"><X :size="13" /></button>
        </div>
      </div>

      <div v-if="s.files.length && ctl.deliverTargets.value.length" class="deliver">
        <HardDriveDownload :size="14" class="dic" />
        <a-switch v-model:checked="s.deliverOn" size="small" />
        <span class="dl">同时存到</span>
        <a-select
          v-if="ctl.deliverTargets.value.length > 1"
          v-model:value="s.deliverWorker"
          size="small"
          :options="ctl.deliverTargets.value.map((w) => ({ value: w, label: workerName(w) }))"
          :popup-match-select-width="false"
          class="dsel"
        />
        <span v-else class="dname">{{ workerName(ctl.deliverTargets.value[0]) }}</span>
        <InfoTip text="发送时先把这条消息的全部附件（原文件）存到那台电脑的「下载/Limon」文件夹。" />
      </div>
      </div>

      <div class="input-row">
        <a-dropdown :trigger="['click']" :menu="plusMenu" placement="topLeft">
          <button type="button" class="round plus" aria-label="添加文件"><Plus :size="18" /></button>
        </a-dropdown>
        <div class="field">
          <a-textarea
            ref="ta"
            v-model:value="s.text"
            :placeholder="placeholder"
            :auto-size="{ minRows: 1, maxRows: 8 }"
            variant="borderless"
            class="input"
            @keydown="onKeydown"
            @keyup="syncCaret"
            @click="syncCaret"
            @input="syncCaret"
            @paste="onPaste"
          />
        </div>
        <!-- AI 工作中：停止一直在；有内容时旁边多一个发送（点 = 插话，长按 / 右键选排队） -->
        <a-tooltip v-if="s.busy" title="停止">
          <button type="button" class="round send stop" aria-label="停止" @click="ctl.stop()"><Square :size="13" fill="currentColor" /></button>
        </a-tooltip>
        <a-dropdown v-if="s.busy && hasContent" v-model:open="sendMenuOpen" :trigger="['contextmenu']" :menu="sendMenu" placement="topRight">
          <a-tooltip :title="ui.compact ? undefined : '插话（右键可选排队）'" :mouse-enter-delay="0.6">
            <button
              type="button"
              class="round send"
              :disabled="!ctl.canSend.value"
              aria-label="插话"
              @click="onSendClick"
              @touchstart.passive="pressStart"
              @touchend="pressEnd"
              @touchcancel="pressEnd"
              @mousedown="pressStart"
              @mouseup="pressEnd"
              @mouseleave="pressEnd"
            ><ArrowUp :size="18" :stroke-width="2.2" /></button>
          </a-tooltip>
        </a-dropdown>
        <a-tooltip v-else-if="!s.busy" :title="ui.compact ? undefined : sendHint" :mouse-enter-delay="0.6">
          <button type="button" class="round send" :disabled="!ctl.canSend.value" aria-label="发送" @click="submit()"><ArrowUp :size="18" :stroke-width="2.2" /></button>
        </a-tooltip>
      </div>
    </div>
    <input ref="fileInput" type="file" multiple hidden @change="onPick" />
  </div>
</template>

<style scoped>
.composer {
  width: 100%;
  max-width: 820px;
  margin: 0 auto;
  padding: 0 16px 14px;
}
.queued {
  font-size: 12px;
  color: var(--lm-text-2);
  padding: 0 6px 6px;
}
.box {
  /* 输入区比外框略深一点，和上方的附件、引用区分开 */
  --field-bg: rgba(31, 35, 40, 0.035);
  --field-bg-focus: rgba(31, 35, 40, 0.02);
  --field-line: rgba(31, 35, 40, 0.06);
  position: relative;
  border: 1px solid var(--lm-border);
  border-radius: 22px;
  background: var(--ch-input);
  padding: 6px;
  box-shadow: 0 1px 2px rgba(0, 0, 0, 0.03), 0 6px 20px -8px rgba(0, 0, 0, 0.08);
  transition: border-color 0.18s ease-out, box-shadow 0.18s ease-out;
}
:global([data-theme='dark']) .box {
  --field-bg: rgba(255, 255, 255, 0.035);
  --field-bg-focus: rgba(255, 255, 255, 0.05);
  --field-line: rgba(255, 255, 255, 0.06);
  box-shadow: 0 1px 2px rgba(0, 0, 0, 0.3), 0 8px 24px -10px rgba(0, 0, 0, 0.5);
}
.box:focus-within {
  border-color: color-mix(in srgb, var(--lm-accent) 55%, var(--lm-border));
  box-shadow: 0 0 0 3px color-mix(in srgb, var(--lm-accent) 12%, transparent), 0 6px 20px -8px rgba(0, 0, 0, 0.08);
}
.top-area {
  padding: 4px 4px 6px;
  margin-bottom: 6px;
  border-bottom: 1px solid var(--field-line);
}
.top-area > :last-child {
  padding-bottom: 2px;
}
.input-row {
  display: flex;
  align-items: flex-end;
  gap: 6px;
}
.field {
  flex: 1;
  min-width: 0;
  display: flex;
  border-radius: 16px;
  background: var(--field-bg);
  box-shadow: inset 0 0 0 1px var(--field-line);
  transition: background 0.18s ease-out;
}
.box:focus-within .field {
  background: var(--field-bg-focus);
}
.input {
  flex: 1;
  min-width: 0;
  padding: 7px 12px !important;
  font-size: 15px;
  line-height: 1.5;
  resize: none;
  background: transparent !important;
  box-shadow: none !important;
}
.input-row :deep(textarea),
.input-row :deep(textarea:hover),
.input-row :deep(textarea:focus) {
  border-color: transparent !important;
  box-shadow: none !important;
  background: transparent !important;
  outline: none !important;
}
.round {
  flex: none;
  transition: background 0.15s ease-out, color 0.15s ease-out, transform 0.15s ease-out;
  display: inline-flex;
  align-items: center;
  justify-content: center;
  width: 36px;
  height: 36px;
  border: 0;
  border-radius: 50%;
  cursor: pointer;
}
.plus {
  background: transparent;
  color: var(--lm-text-2);
}
.plus:hover {
  background: var(--ch-hover);
  color: var(--lm-text);
}
.send {
  background: var(--lm-text);
  color: var(--ch-main);
}
.send:not(:disabled):active {
  transform: scale(0.94);
}
.send:disabled {
  background: var(--lm-border);
  color: var(--lm-text-3);
  cursor: default;
}
.send.stop {
  background: var(--lm-text);
}
.chips {
  display: flex;
  flex-wrap: wrap;
  gap: 6px;
  padding: 0 0 6px;
}
.chip {
  position: relative;
  display: flex;
  align-items: center;
  gap: 8px;
  max-width: 260px;
  padding: 6px 28px 6px 6px;
  border: 1px solid var(--lm-border);
  border-radius: 10px;
  background: var(--ch-main);
  overflow: hidden;
}
.chip.failed {
  border-color: var(--lm-danger);
}
.thumb {
  width: 34px;
  height: 34px;
  border-radius: 6px;
  object-fit: cover;
  flex: none;
}
.ficon {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  width: 34px;
  height: 34px;
  border-radius: 6px;
  background: var(--ch-hover);
  color: var(--lm-text-2);
  flex: none;
}
.chip.ref .ficon {
  color: var(--lm-accent-text);
}
.cinfo {
  display: flex;
  flex-direction: column;
  min-width: 0;
}
.cname {
  font-size: 12.5px;
  font-weight: 550;
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
}
.csub {
  font-size: 11.5px;
  color: var(--lm-text-3);
  white-space: nowrap;
  overflow: hidden;
  text-overflow: ellipsis;
}
.chip.failed .csub {
  color: var(--lm-danger);
}
.bar {
  position: absolute;
  left: 0;
  right: 0;
  bottom: 0;
  height: 2px;
  background: var(--lm-border);
}
.bar span {
  display: block;
  height: 100%;
  background: var(--lm-accent);
  transition: width 0.2s;
}
.cx {
  position: absolute;
  top: 4px;
  right: 4px;
  display: inline-flex;
  align-items: center;
  justify-content: center;
  width: 20px;
  height: 20px;
  border: 0;
  border-radius: 50%;
  background: transparent;
  color: var(--lm-text-3);
  cursor: pointer;
}
.cx:hover {
  background: var(--ch-hover);
  color: var(--lm-text);
}
.deliver {
  display: flex;
  align-items: center;
  gap: 8px;
  padding: 2px 2px 4px;
  font-size: 13px;
  color: var(--lm-text-2);
}
.dic {
  color: var(--lm-text-3);
}
.dname {
  color: var(--lm-text);
  font-weight: 550;
}
.dsel {
  min-width: 120px;
}
.slash {
  position: absolute;
  left: 0;
  right: 0;
  bottom: calc(100% + 6px);
  z-index: 5;
  max-height: 300px;
  overflow-y: auto;
  border: 1px solid var(--lm-border);
  border-radius: 12px;
  background: var(--lm-surface);
  box-shadow: 0 8px 28px rgba(0, 0, 0, 0.12);
  padding: 6px;
  transform-origin: bottom center;
  animation: pop-up 0.16s ease-out;
}
@keyframes pop-up {
  from {
    opacity: 0;
    transform: translateY(4px) scale(0.98);
  }
}
@media (prefers-reduced-motion: reduce) {
  .slash,
  .round,
  .box,
  .field {
    animation: none;
    transition: none;
  }
}
.slash-head {
  font-size: 11.5px;
  color: var(--lm-text-3);
  padding: 4px 8px;
}
.slash-item {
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
}
.slash-item.on {
  background: var(--ch-hover);
}
.slash-name {
  font-family: var(--lm-mono);
  font-size: 13px;
  flex: none;
}
.sug-ic {
  color: var(--lm-text-2);
  flex: none;
  align-self: center;
}
.sug-name {
  font-size: 13.5px;
  font-weight: 550;
  flex: none;
}
.sug-st {
  display: inline-flex;
  align-items: center;
  gap: 4px;
  font-size: 12px;
  color: var(--lm-text-3);
  flex: none;
}
.sug-dot {
  width: 6px;
  height: 6px;
  border-radius: 50%;
  background: var(--lm-text-3);
}
.sug-dot.on {
  background: var(--lm-success);
}
.sug-added {
  margin-left: auto;
  display: inline-flex;
  align-items: center;
  gap: 3px;
  font-size: 12px;
  color: var(--lm-accent-text);
  flex: none;
}
.slash-desc {
  font-size: 12.5px;
  color: var(--lm-text-2);
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
}
@media (max-width: 600px) {
  .composer {
    padding: 0 10px 10px;
  }
  .chip {
    max-width: 200px;
  }
}
</style>
