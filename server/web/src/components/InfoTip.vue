<script setup lang="ts">
import { Info } from 'lucide-vue-next'

// 说明文字收进 (i) 图标，点开看
withDefaults(defineProps<{ text?: string; width?: number }>(), { width: 320 })
</script>

<template>
  <a-popover trigger="click" placement="bottomLeft" :styles="{ container: { maxWidth: width + 'px' } }">
    <template #content>
      <div class="info-tip"><slot>{{ text }}</slot></div>
    </template>
    <button type="button" class="info-btn" aria-label="说明" @click.stop.prevent>
      <Info :size="14" />
    </button>
  </a-popover>
</template>

<style scoped>
.info-btn {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  width: 20px;
  height: 20px;
  border: 0;
  padding: 0;
  margin: 0 2px;
  border-radius: 5px;
  background: transparent;
  color: var(--lm-text-3);
  cursor: pointer;
  vertical-align: -4px;
}
.info-btn:hover {
  color: var(--lm-accent-text);
  background: var(--lm-hover);
}
.info-tip {
  line-height: 1.65;
  font-size: 13px;
  color: var(--lm-text-2);
  white-space: pre-line;
}
</style>
