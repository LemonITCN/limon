<script setup lang="ts">
import { onBeforeUnmount, reactive, watch } from 'vue'
import { Download, Minus, Plus, RotateCcw, X } from 'lucide-vue-next'
import { attachmentUrl } from '../api'
import { ui } from '../ui'

// 全屏看图：滚轮 / 按钮缩放、拖动、下载原图，Esc 关闭
const v = reactive({ scale: 1, x: 0, y: 0, drag: false, sx: 0, sy: 0 })

function reset() {
  Object.assign(v, { scale: 1, x: 0, y: 0 })
}
watch(
  () => ui.viewer.open,
  (o) => {
    reset()
    if (o) window.addEventListener('keydown', onKey)
    else window.removeEventListener('keydown', onKey)
  },
)
onBeforeUnmount(() => window.removeEventListener('keydown', onKey))

function onKey(e: KeyboardEvent) {
  if (e.key === 'Escape') close()
}
function close() {
  ui.viewer.open = false
}
function zoom(f: number) {
  v.scale = Math.min(8, Math.max(0.2, v.scale * f))
}
function onWheel(e: WheelEvent) {
  e.preventDefault()
  zoom(e.deltaY < 0 ? 1.12 : 1 / 1.12)
}
function down(e: PointerEvent) {
  v.drag = true
  v.sx = e.clientX - v.x
  v.sy = e.clientY - v.y
  ;(e.target as HTMLElement).setPointerCapture?.(e.pointerId)
}
function move(e: PointerEvent) {
  if (!v.drag) return
  v.x = e.clientX - v.sx
  v.y = e.clientY - v.sy
}
function up() {
  v.drag = false
}
</script>

<template>
  <Teleport to="body">
    <div v-if="ui.viewer.open" class="viewer" @wheel="onWheel">
      <div class="tools">
        <span class="name">{{ ui.viewer.name }}</span>
        <button type="button" aria-label="缩小" @click="zoom(1 / 1.25)"><Minus :size="17" /></button>
        <span class="pct">{{ Math.round(v.scale * 100) }}%</span>
        <button type="button" aria-label="放大" @click="zoom(1.25)"><Plus :size="17" /></button>
        <button type="button" aria-label="还原" @click="reset"><RotateCcw :size="16" /></button>
        <a :href="attachmentUrl(ui.viewer.id)" :download="ui.viewer.name || '图片'" aria-label="下载"><Download :size="17" /></a>
        <button type="button" aria-label="关闭" @click="close"><X :size="19" /></button>
      </div>
      <div class="stage" @click.self="close">
        <img
          :src="attachmentUrl(ui.viewer.id)"
          :alt="ui.viewer.name"
          draggable="false"
          :style="{ transform: `translate(${v.x}px, ${v.y}px) scale(${v.scale})`, cursor: v.drag ? 'grabbing' : 'grab' }"
          @pointerdown="down"
          @pointermove="move"
          @pointerup="up"
          @pointercancel="up"
          @dblclick="v.scale === 1 ? zoom(2) : reset()"
        />
      </div>
    </div>
  </Teleport>
</template>

<style scoped>
.viewer {
  position: fixed;
  inset: 0;
  z-index: 1500;
  background: rgba(10, 11, 12, 0.92);
  display: flex;
  flex-direction: column;
}
.tools {
  display: flex;
  align-items: center;
  gap: 4px;
  height: 52px;
  padding: 0 12px 0 18px;
  color: #e8eaed;
  flex: none;
}
.name {
  flex: 1;
  min-width: 0;
  font-size: 13.5px;
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
}
.pct {
  font-size: 12.5px;
  min-width: 44px;
  text-align: center;
  font-variant-numeric: tabular-nums;
}
.tools button,
.tools a {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  width: 36px;
  height: 36px;
  border: 0;
  border-radius: 8px;
  background: transparent;
  color: #e8eaed;
  cursor: pointer;
}
.tools button:hover,
.tools a:hover {
  background: rgba(255, 255, 255, 0.1);
}
.stage {
  flex: 1;
  min-height: 0;
  display: flex;
  align-items: center;
  justify-content: center;
  overflow: hidden;
  touch-action: none;
}
.stage img {
  max-width: 92%;
  max-height: 92%;
  object-fit: contain;
  user-select: none;
  transition: transform 0.05s;
}
</style>
