<script setup lang="ts">
import { computed, ref } from 'vue'
import { Check, ChevronDown } from 'lucide-vue-next'
import * as api from '../api'
import { chat, modelInfo } from '../store'

// 模型选择：按供应商分组，带「看图」「画图」标记；传了 effort 时，可调档的模型下面多一节「思考等级」
const props = defineProps<{ model: api.ModelRef | null; block?: boolean; effort?: string }>()
const emit = defineEmits<{ select: [m: api.ModelRef]; effort: [e: string] }>()
const open = ref(false)

const groups = computed(() => {
  const map = new Map<string, { name: string; items: api.ModelInfo[] }>()
  for (const m of chat.models) {
    const g = map.get(m.provider_id) ?? { name: m.provider_name, items: [] }
    g.items.push(m)
    map.set(m.provider_id, g)
  }
  return [...map.values()]
})
const current = computed(() => modelInfo(props.model) ?? chat.models.find((m) => m.kind !== 'image'))
const label = computed(() => current.value?.name || current.value?.model_id || '选择模型')
const isOn = (m: api.ModelInfo) => !!current.value && m.provider_id === current.value.provider_id && m.model_id === current.value.model_id

const efforts = computed(() => (props.effort === undefined ? [] : (current.value?.efforts ?? [])))
const EFFORT_LABELS: Record<string, string> = { '': '模型默认', none: '关闭', minimal: '最少', low: '低', medium: '中', high: '高', xhigh: '很高', max: '最高' }
const effortLabel = (e: string) => EFFORT_LABELS[e] ?? e

function pickEffort(e: string) {
  open.value = false
  emit('effort', e)
}

function pick(m: api.ModelInfo) {
  open.value = false
  emit('select', { provider_id: m.provider_id, model_id: m.model_id })
}
</script>

<template>
  <a-popover v-model:open="open" trigger="click" placement="bottomLeft" :arrow="false" :styles="{ container: { padding: '6px' } }">
    <template #content>
      <div class="mlist">
        <div v-if="!chat.models.length" class="empty">没有可用的模型，请联系管理员</div>
        <div v-for="g in groups" :key="g.name" class="g">
          <div class="gt">{{ g.name }}</div>
          <button v-for="m in g.items" :key="m.model_id" type="button" class="mi" :class="{ on: isOn(m) }" @click="pick(m)">
            <span class="mn">{{ m.name || m.model_id }}</span>
            <span v-if="m.vision" class="tag">看图</span>
            <span v-if="m.kind === 'image'" class="tag accent">画图</span>
            <Check v-if="isOn(m)" :size="15" class="ck" />
          </button>
        </div>
        <div v-if="efforts.length" class="g eff">
          <div class="gt">思考等级</div>
          <button v-for="e in ['', ...efforts]" :key="e" type="button" class="mi" :class="{ on: effort === e }" @click="pickEffort(e)">
            <span class="mn">{{ effortLabel(e) }}</span>
            <Check v-if="effort === e" :size="15" class="ck" />
          </button>
        </div>
      </div>
    </template>
    <slot :label="label">
      <button type="button" class="trigger" :class="{ block }">
        <span class="tl">{{ label }}</span>
        <ChevronDown :size="14" />
      </button>
    </slot>
  </a-popover>
</template>

<style scoped>
.trigger {
  display: inline-flex;
  align-items: center;
  gap: 4px;
  height: 32px;
  max-width: 220px;
  padding: 0 8px 0 10px;
  border: 0;
  border-radius: 8px;
  background: transparent;
  color: var(--lm-text);
  font-size: 14px;
  font-weight: 550;
  cursor: pointer;
}
.trigger.block {
  width: 100%;
  max-width: none;
  justify-content: space-between;
  border: 1px solid var(--lm-border);
  font-weight: 400;
}
.trigger:hover {
  background: var(--ch-hover);
}
.tl {
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
}
.mlist {
  width: 280px;
  max-height: 60vh;
  overflow-y: auto;
}
.gt {
  font-size: 11.5px;
  color: var(--lm-text-3);
  padding: 8px 10px 4px;
}
.mi {
  display: flex;
  align-items: center;
  gap: 6px;
  width: 100%;
  padding: 8px 10px;
  border: 0;
  border-radius: 8px;
  background: transparent;
  color: var(--lm-text);
  font-size: 13.5px;
  text-align: left;
  cursor: pointer;
}
.mi:hover {
  background: var(--ch-hover);
}
.mn {
  flex: 1;
  min-width: 0;
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
}
.tag {
  font-size: 11px;
  padding: 0 6px;
  border-radius: 5px;
  background: var(--lm-neutral-bg);
  color: var(--lm-text-2);
  line-height: 18px;
}
.tag.accent {
  background: var(--lm-accent-bg);
  color: var(--lm-accent-text);
}
.ck {
  color: var(--lm-accent-text);
}
.eff {
  margin-top: 4px;
  padding-top: 4px;
  border-top: 1px solid var(--lm-border);
}
.empty {
  padding: 14px;
  color: var(--lm-text-2);
  font-size: 13px;
}
</style>
