<script setup lang="ts">
import { computed, onMounted, ref } from 'vue'
import InfoTip from '@/components/InfoTip.vue'
import * as api from '../api'
import { toast } from '@/utils/feedback'

// 个人指令（docs/platform.md 3）：每次对话都会带上，模型不会改它
const text = ref('')
const saved = ref('')
const busy = ref(false)
onMounted(async () => {
  try {
    text.value = saved.value = (await api.instructions()).instructions
  } catch {
    /* 已统一提示 */
  }
})
const size = computed(() => new Blob([text.value]).size)
const over = computed(() => size.value > 20 * 1024)

async function save() {
  if (over.value) return
  busy.value = true
  try {
    await api.putInstructions(text.value)
    saved.value = text.value
    toast.success('已保存')
  } catch {
    /* 已统一提示 */
  } finally {
    busy.value = false
  }
}
</script>

<template>
  <div>
    <h2 class="ch-h2">指令 <InfoTip text="每次对话都会带上，模型不会改它。比如「回答尽量简短」「我在北京，用公制单位」。" /></h2>
    <a-textarea v-model:value="text" :auto-size="{ minRows: 10, maxRows: 28 }" placeholder="写给 Limon 的长期要求" :status="over ? 'error' : undefined" />
    <div class="bar">
      <span class="cnt" :class="{ over }">{{ (size / 1024).toFixed(1) }} / 20 KB</span>
      <a-button type="primary" :loading="busy" :disabled="over || text === saved" @click="save">保存</a-button>
    </div>
  </div>
</template>

<style scoped>
.bar {
  display: flex;
  align-items: center;
  justify-content: space-between;
  margin-top: 10px;
}
.cnt {
  font-size: 12.5px;
  color: var(--lm-text-3);
}
.cnt.over {
  color: var(--lm-danger);
}
</style>
