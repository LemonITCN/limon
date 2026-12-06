<script setup lang="ts">
import { ref } from 'vue'
import { Check, Monitor } from 'lucide-vue-next'
import { chat } from '../store'
import { osLabel } from '@/utils/format'

// 引用 worker：多选，显示在线状态
defineProps<{ selected: string[] }>()
const emit = defineEmits<{ toggle: [id: string] }>()
const open = ref(false)
</script>

<template>
  <a-popover v-model:open="open" trigger="click" placement="bottomRight" :arrow="false" :styles="{ container: { padding: '6px' } }">
    <template #content>
      <div class="wl">
        <div class="wt">引用 Worker</div>
        <div v-if="!chat.workers.length" class="empty">没有分配给你的 Worker</div>
        <button v-for="w in chat.workers" :key="w.id" type="button" class="wi" @click="emit('toggle', w.id)">
          <span class="box" :class="{ on: selected.includes(w.id) }"><Check v-if="selected.includes(w.id)" :size="12" :stroke-width="3" /></span>
          <Monitor :size="16" class="mic" />
          <span class="wm">
            <span class="wn">{{ w.name }}</span>
            <span class="ws"><span class="dot" :class="{ on: w.online }" />{{ w.online ? '在线' : '离线' }} · {{ osLabel(w.os) }}</span>
          </span>
        </button>
      </div>
    </template>
    <slot />
  </a-popover>
</template>

<style scoped>
.wl {
  width: 260px;
  max-height: 60vh;
  overflow-y: auto;
}
.wt {
  font-size: 11.5px;
  color: var(--lm-text-3);
  padding: 6px 10px 4px;
}
.empty {
  padding: 12px 10px;
  color: var(--lm-text-2);
  font-size: 13px;
}
.wi {
  display: flex;
  align-items: center;
  gap: 10px;
  width: 100%;
  padding: 8px 10px;
  border: 0;
  border-radius: 8px;
  background: transparent;
  color: var(--lm-text);
  text-align: left;
  cursor: pointer;
}
.wi:hover {
  background: var(--ch-hover);
}
.box {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  width: 16px;
  height: 16px;
  border: 1.5px solid var(--lm-border);
  border-radius: 4px;
  flex: none;
}
.box.on {
  background: var(--lm-brand);
  border-color: var(--lm-brand);
  color: var(--lm-on-brand);
}
.mic {
  color: var(--lm-text-2);
  flex: none;
}
.wm {
  display: flex;
  flex-direction: column;
  min-width: 0;
}
.wn {
  font-size: 13.5px;
  font-weight: 550;
}
.ws {
  display: inline-flex;
  align-items: center;
  gap: 5px;
  font-size: 12px;
  color: var(--lm-text-3);
}
.dot {
  width: 6px;
  height: 6px;
  border-radius: 50%;
  background: var(--lm-text-3);
}
.dot.on {
  background: var(--lm-success);
}
</style>
