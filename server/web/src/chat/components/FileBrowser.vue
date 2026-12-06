<script setup lang="ts">
import { computed, nextTick, ref, watch } from 'vue'
import { ArrowLeft, ChevronRight, File as FileIcon, Folder, HardDrive, Home, Monitor } from 'lucide-vue-next'
import { errorText } from '@/api'
import * as api from '../api'
import { chat } from '../store'
import { bytes, timeLabel } from '../util'
import { ui } from '../ui'
import { osLabel } from '@/utils/format'

// worker 文件浏览器（docs/ui.md 6.2）：先选电脑 → 驱动器 → 逐级进入；可多选文件与文件夹，或「选择当前文件夹」
const props = defineProps<{ open: boolean; preferred: string[] }>()
const emit = defineEmits<{ 'update:open': [v: boolean]; pick: [refs: api.FileRef[]] }>()

const worker = ref<string>('')
const listing = ref<api.FsListing | null>(null)
const loading = ref(false)
const error = ref('')
const selected = ref<Map<string, boolean>>(new Map())

const online = computed(() => {
  const l = chat.workers.filter((w) => w.online)
  return [...l.filter((w) => props.preferred.includes(w.id)), ...l.filter((w) => !props.preferred.includes(w.id))]
})
const workerInfo = computed(() => chat.workers.find((w) => w.id === worker.value))

watch(
  () => props.open,
  (o) => {
    if (!o) return
    selected.value = new Map()
    listing.value = null
    error.value = ''
    worker.value = ''
    if (online.value.length === 1) chooseWorker(online.value[0].id)
  },
)

async function chooseWorker(id: string) {
  worker.value = id
  selected.value = new Map()
  await go('')
}

async function go(path: string) {
  loading.value = true
  error.value = ''
  try {
    listing.value = await api.workerFs(worker.value, path)
  } catch (e) {
    error.value = errorText(e)
  } finally {
    loading.value = false
  }
}

// 路径长时面包屑滚到最右，看得到当前所在
const crumbsEl = ref<HTMLElement | null>(null)
watch(listing, () => nextTick(() => crumbsEl.value && (crumbsEl.value.scrollLeft = crumbsEl.value.scrollWidth)))

const entries = computed(() => {
  const l = listing.value?.entries ?? []
  if (!listing.value?.path) return l
  return [...l.filter((e) => e.is_dir), ...l.filter((e) => !e.is_dir)]
})

/** 面包屑：按路径分隔符拆开 */
const crumbs = computed(() => {
  const p = listing.value?.path ?? ''
  if (!p) return []
  const win = /^[A-Za-z]:[\\/]/.test(p) || p.includes('\\')
  const sep = win ? '\\' : '/'
  const parts = p.split(/[\\/]/).filter(Boolean)
  const out: { name: string; path: string }[] = []
  let acc = win ? '' : '/'
  if (!win) out.push({ name: '/', path: '/' })
  for (const part of parts) {
    acc = win ? (acc ? acc + (acc.endsWith(sep) ? '' : sep) + part : part + sep) : acc + (acc.endsWith('/') ? '' : '/') + part
    out.push({ name: part, path: acc })
  }
  return out
})

function toggle(e: api.FsEntry) {
  const m = new Map(selected.value)
  if (m.has(e.path)) m.delete(e.path)
  else m.set(e.path, e.is_dir)
  selected.value = m
}

function enterDir(e: api.FsEntry) {
  if (e.is_dir) go(e.path)
}

function pickCurrent() {
  if (!listing.value?.path) return
  emit('pick', [{ worker_id: worker.value, path: listing.value.path, is_dir: true }])
  emit('update:open', false)
}

function pickSelected() {
  const refs = [...selected.value.entries()].map(([path, is_dir]) => ({ worker_id: worker.value, path, is_dir }))
  if (!refs.length) return
  emit('pick', refs)
  emit('update:open', false)
}
</script>

<template>
  <a-modal
    :open="open"
    :title="worker ? workerInfo?.name || '选择文件' : '从电脑选择'"
    :width="ui.compact ? '100%' : 680"
    :footer="null"
    :styles="{ body: { padding: 0 } }"
    class="fb-modal"
    destroy-on-hidden
    @update:open="(v: boolean) => emit('update:open', v)"
  >
    <div v-if="!worker" class="workers">
      <div v-if="!online.length" class="empty">没有在线的 Worker</div>
      <button v-for="w in online" :key="w.id" type="button" class="wrow" @click="chooseWorker(w.id)">
        <Monitor :size="18" class="ic" />
        <span class="wm">
          <span class="wn">{{ w.name }}</span>
          <span class="ws">{{ osLabel(w.os) }} · {{ w.hostname }}</span>
        </span>
        <span v-if="preferred.includes(w.id)" class="tag">已引用</span>
        <ChevronRight :size="16" class="ic" />
      </button>
    </div>

    <template v-else>
      <div class="bar">
        <a-tooltip :title="listing?.path ? '上一级' : online.length > 1 ? '换一台电脑' : ''">
          <button
            type="button"
            class="ib"
            aria-label="返回"
            :disabled="!listing?.path && online.length <= 1"
            @click="listing?.path ? go(listing.parent ?? '') : (worker = '')"
          >
            <ArrowLeft :size="16" />
          </button>
        </a-tooltip>
        <div ref="crumbsEl" class="crumbs">
          <button type="button" class="crumb" @click="go('')">此电脑</button>
          <template v-for="c in crumbs" :key="c.path">
            <ChevronRight :size="13" class="sep" />
            <button type="button" class="crumb" @click="go(c.path)">{{ c.name }}</button>
          </template>
        </div>
      </div>

      <div class="list">
        <div v-if="loading" class="empty"><a-spin size="small" /></div>
        <div v-else-if="error" class="empty err">{{ error }}</div>
        <div v-else-if="!entries.length" class="empty">空文件夹</div>
        <div v-for="e in loading || error ? [] : entries" :key="e.path" class="frow" :class="{ on: selected.has(e.path) }" @dblclick="enterDir(e)">
          <a-checkbox :checked="selected.has(e.path)" @change="toggle(e)" />
          <button type="button" class="fname" @click="e.is_dir ? enterDir(e) : toggle(e)">
            <component :is="e.is_drive ? (e.path === listing?.home ? Home : HardDrive) : e.is_dir ? Folder : FileIcon" :size="17" class="fic" :class="{ dir: e.is_dir }" />
            <span class="fn">{{ e.name }}</span>
          </button>
          <span class="fs">{{ e.is_dir ? '' : bytes(e.size) }}</span>
          <span class="fm">{{ e.modified ? timeLabel(e.modified) : '' }}</span>
        </div>
        <div v-if="listing?.truncated" class="empty small">文件太多，只列出了一部分</div>
      </div>

      <div class="foot">
        <span class="cnt">{{ selected.size ? `已选 ${selected.size} 项` : '' }}</span>
        <a-button v-if="listing?.path" @click="pickCurrent">选择当前文件夹</a-button>
        <a-button type="primary" :disabled="!selected.size" @click="pickSelected">引用所选</a-button>
      </div>
    </template>
  </a-modal>
</template>

<style scoped>
.workers {
  padding: 8px;
}
.wrow {
  display: flex;
  align-items: center;
  gap: 12px;
  width: 100%;
  padding: 12px;
  border: 0;
  border-radius: 10px;
  background: transparent;
  color: var(--lm-text);
  text-align: left;
  cursor: pointer;
}
.wrow:hover {
  background: var(--ch-hover);
}
.ic {
  color: var(--lm-text-2);
  flex: none;
}
.wm {
  flex: 1;
  display: flex;
  flex-direction: column;
  min-width: 0;
}
.wn {
  font-weight: 600;
}
.ws {
  font-size: 12px;
  color: var(--lm-text-3);
}
.tag {
  font-size: 11px;
  padding: 0 6px;
  border-radius: 5px;
  background: var(--lm-accent-bg);
  color: var(--lm-accent-text);
  line-height: 18px;
}
.bar {
  display: flex;
  align-items: center;
  gap: 6px;
  padding: 8px 12px;
  border-bottom: 1px solid var(--lm-border);
}
.ib {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  width: 30px;
  height: 30px;
  border: 0;
  border-radius: 7px;
  background: transparent;
  color: var(--lm-text-2);
  cursor: pointer;
  flex: none;
}
.ib:hover:not(:disabled) {
  background: var(--ch-hover);
  color: var(--lm-text);
}
.ib:disabled {
  opacity: 0.35;
  cursor: default;
}
.crumbs {
  display: flex;
  align-items: center;
  gap: 2px;
  min-width: 0;
  overflow-x: auto;
  white-space: nowrap;
  scrollbar-width: none;
}
.crumb {
  border: 0;
  background: transparent;
  color: var(--lm-text-2);
  font-size: 13px;
  padding: 3px 5px;
  border-radius: 5px;
  cursor: pointer;
}
.crumb:last-child {
  color: var(--lm-text);
  font-weight: 550;
}
.crumb:hover {
  background: var(--ch-hover);
}
.sep {
  color: var(--lm-text-3);
  flex: none;
}
.list {
  height: min(52vh, 440px);
  overflow-y: auto;
  padding: 4px 6px;
}
.empty {
  padding: 40px 0;
  text-align: center;
  color: var(--lm-text-3);
  font-size: 13px;
}
.empty.err {
  color: var(--lm-danger);
}
.empty.small {
  padding: 10px 0;
}
.frow {
  display: flex;
  align-items: center;
  gap: 10px;
  padding: 4px 8px;
  border-radius: 8px;
}
.frow:hover {
  background: var(--ch-hover);
}
.frow.on {
  background: var(--ch-active);
}
.fname {
  flex: 1;
  min-width: 0;
  display: flex;
  align-items: center;
  gap: 8px;
  border: 0;
  background: transparent;
  color: var(--lm-text);
  font-size: 13.5px;
  text-align: left;
  padding: 5px 0;
  cursor: pointer;
}
.fic {
  color: var(--lm-text-3);
  flex: none;
}
.fic.dir {
  color: var(--lm-accent-text);
}
.fn {
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
}
.fs,
.fm {
  font-size: 12px;
  color: var(--lm-text-3);
  white-space: nowrap;
  flex: none;
}
.fs {
  width: 70px;
  text-align: right;
}
.fm {
  width: 96px;
  text-align: right;
}
.foot {
  display: flex;
  align-items: center;
  gap: 8px;
  padding: 10px 14px;
  border-top: 1px solid var(--lm-border);
}
.cnt {
  flex: 1;
  font-size: 13px;
  color: var(--lm-text-2);
}
@media (max-width: 600px) {
  .fm {
    display: none;
  }
}
</style>
