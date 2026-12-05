<script setup lang="ts">
import { Copy } from 'lucide-vue-next'
import { copyText } from '@/utils/feedback'

defineProps<{ value: string; block?: boolean }>()
</script>

<template>
  <div class="copy-field" :class="{ block }">
    <code class="val">{{ value }}</code>
    <a-tooltip title="复制">
      <button type="button" class="btn" aria-label="复制" @click="copyText(value)"><Copy :size="14" /></button>
    </a-tooltip>
  </div>
</template>

<style scoped>
.copy-field {
  display: inline-flex;
  align-items: flex-start;
  gap: 6px;
  max-width: 100%;
  background: var(--lm-code-bg);
  border: 1px solid var(--lm-border);
  border-radius: 8px;
  padding: 6px 6px 6px 10px;
}
.copy-field.block {
  display: flex;
  width: 100%;
}
.val {
  flex: 1;
  min-width: 0;
  font-family: var(--lm-mono);
  font-size: 12.5px;
  word-break: break-all;
  line-height: 22px;
}
.btn {
  flex: none;
  display: inline-flex;
  align-items: center;
  justify-content: center;
  width: 24px;
  height: 24px;
  border: 0;
  border-radius: 6px;
  background: transparent;
  color: var(--lm-text-2);
  cursor: pointer;
}
.btn:hover {
  background: var(--lm-hover);
  color: var(--lm-text);
}
</style>
