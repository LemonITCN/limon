<script setup lang="ts">
import { nextTick, onMounted, ref, watch } from 'vue'
import { ChevronDown } from 'lucide-vue-next'

// 只读的长文本预览：默认显示前几行，超出时可展开（定时任务的提示词、笔记）
const props = withDefaults(defineProps<{ text: string; lines?: number; empty?: string }>(), { lines: 4, empty: '（空）' })
const open = ref(false)
const over = ref(false)
const box = ref<HTMLElement | null>(null)

async function measure() {
  await nextTick()
  const el = box.value
  if (!el) return
  over.value = open.value ? true : el.scrollHeight > el.clientHeight + 2
}
onMounted(measure)
watch(() => props.text, () => {
  open.value = false
  measure()
})
</script>

<template>
  <div class="fold" :class="{ open, over }">
    <div v-if="text" ref="box" class="fold-text" :style="{ '--lines': lines }">{{ text }}</div>
    <div v-else class="fold-empty">{{ empty }}</div>
    <button v-if="text && over" type="button" class="fold-toggle" @click="open = !open">
      <span>{{ open ? '收起' : '展开全部' }}</span>
      <ChevronDown :size="14" class="chev" />
    </button>
  </div>
</template>

<style scoped>
.fold {
  border: 1px solid var(--lm-border);
  border-radius: 10px;
  background: var(--lm-surface-2);
  padding: 10px 12px;
}
.fold-text {
  font-size: 13.5px;
  line-height: 1.6;
  color: var(--lm-text);
  white-space: pre-wrap;
  word-break: break-word;
  max-height: calc(var(--lines) * 1.6em);
  overflow: hidden;
}
.over:not(.open) .fold-text {
  -webkit-mask-image: linear-gradient(to bottom, #000 calc(100% - 1.6em), transparent);
  mask-image: linear-gradient(to bottom, #000 calc(100% - 1.6em), transparent);
}
.open .fold-text {
  max-height: none;
}
.fold-empty {
  font-size: 13px;
  color: var(--lm-text-3);
}
.fold-toggle {
  display: inline-flex;
  align-items: center;
  gap: 3px;
  margin-top: 6px;
  padding: 0;
  border: 0;
  background: none;
  color: var(--lm-text-2);
  font: inherit;
  font-size: 12.5px;
  cursor: pointer;
}
.fold-toggle:hover {
  color: var(--lm-text);
}
.chev {
  transition: transform 0.2s ease-out;
}
.open .chev {
  transform: rotate(180deg);
}
@media (prefers-reduced-motion: reduce) {
  .chev {
    transition: none;
  }
}
</style>
