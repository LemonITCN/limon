<script setup lang="ts">
import { nextTick, ref, watch } from 'vue'
import { doRename } from '../actions'
import { ui } from '../ui'

// 重命名会话
const title = ref('')
const busy = ref(false)
const input = ref<{ focus: () => void; select?: () => void } | null>(null)

watch(
  () => ui.rename.open,
  async (o) => {
    if (!o) return
    title.value = ui.rename.title
    await nextTick()
    input.value?.focus()
  },
)

async function ok() {
  if (!title.value.trim()) return
  busy.value = true
  try {
    await doRename(ui.rename.id, title.value)
    ui.rename.open = false
  } catch {
    /* 已统一提示 */
  } finally {
    busy.value = false
  }
}
</script>

<template>
  <a-modal v-model:open="ui.rename.open" title="重命名会话" ok-text="保存" cancel-text="取消" :confirm-loading="busy" :ok-button-props="{ disabled: !title.trim() }" :width="420" @ok="ok">
    <a-input ref="input" v-model:value="title" :maxlength="100" @press-enter="ok" />
  </a-modal>
</template>
