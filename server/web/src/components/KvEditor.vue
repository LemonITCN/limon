<script setup lang="ts">
import { Plus, X } from 'lucide-vue-next'
import type { KeyValue } from '@/api'

// 键值对编辑（环境变量、请求头）
const model = defineModel<KeyValue[]>({ required: true })
defineProps<{ keyPlaceholder?: string; valuePlaceholder?: string; addText?: string }>()

function add() {
  model.value = [...model.value, { key: '', value: '' }]
}
function remove(i: number) {
  model.value = model.value.filter((_, j) => j !== i)
}
</script>

<template>
  <div class="kv">
    <div v-for="(kv, i) in model" :key="i" class="kv-row">
      <a-input v-model:value="kv.key" :placeholder="keyPlaceholder ?? '名称'" class="k" />
      <a-input v-model:value="kv.value" :placeholder="valuePlaceholder ?? '值'" class="v" />
      <button type="button" class="rm" aria-label="删除" @click="remove(i)"><X :size="14" /></button>
    </div>
    <a-button size="small" type="dashed" @click="add"><Plus :size="14" /><span>{{ addText ?? '添加' }}</span></a-button>
  </div>
</template>

<style scoped>
.kv {
  display: flex;
  flex-direction: column;
  gap: 8px;
  align-items: flex-start;
  width: 100%;
}
.kv-row {
  display: flex;
  gap: 6px;
  width: 100%;
  align-items: center;
}
.k {
  flex: 2;
  font-family: var(--lm-mono);
}
.v {
  flex: 3;
  font-family: var(--lm-mono);
}
.rm {
  flex: none;
  display: inline-flex;
  align-items: center;
  justify-content: center;
  width: 28px;
  height: 28px;
  border: 0;
  border-radius: 6px;
  background: transparent;
  color: var(--lm-text-3);
  cursor: pointer;
}
.rm:hover {
  background: var(--lm-hover);
  color: var(--lm-danger);
}
</style>
