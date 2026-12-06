<script setup lang="ts">
import { computed, ref } from 'vue'
import { Copy, Download } from 'lucide-vue-next'
import { copyText } from '@/utils/feedback'

// 展示恢复码；勾选「我已保存」后才能继续
const props = defineProps<{ codes: string[]; okText?: string; fileTitle?: string }>()
const emit = defineEmits<{ done: [] }>()
const saved = ref(false)
const text = computed(() => props.codes.join('\n'))

function download() {
  const blob = new Blob([`${props.fileTitle ?? 'Limon 管理员恢复码'}（每个只能用一次）\n\n${text.value}\n`], { type: 'text/plain' })
  const a = document.createElement('a')
  a.href = URL.createObjectURL(blob)
  a.download = 'limon-recovery-codes.txt'
  a.click()
  setTimeout(() => URL.revokeObjectURL(a.href), 1000)
}
</script>

<template>
  <div class="rc">
    <a-alert type="warning" show-icon message="恢复码只显示这一次" description="手机丢失时可用恢复码代替验证码登录，每个只能用一次。请保存到安全的地方。" />
    <div class="grid">
      <code v-for="c in codes" :key="c">{{ c }}</code>
    </div>
    <div class="ops">
      <a-button size="small" @click="copyText(text)"><Copy :size="14" /><span>复制</span></a-button>
      <a-button size="small" @click="download"><Download :size="14" /><span>下载</span></a-button>
    </div>
    <a-checkbox v-model:checked="saved">我已保存这些恢复码</a-checkbox>
    <a-button type="primary" block :disabled="!saved" @click="emit('done')">{{ okText ?? '进入后台' }}</a-button>
  </div>
</template>

<style scoped>
.rc {
  display: flex;
  flex-direction: column;
  gap: 14px;
}
.grid {
  display: grid;
  grid-template-columns: 1fr 1fr;
  gap: 6px 12px;
  background: var(--lm-code-bg);
  border: 1px solid var(--lm-border);
  border-radius: 10px;
  padding: 12px 16px;
}
.grid code {
  font-family: var(--lm-mono);
  font-size: 13.5px;
  letter-spacing: 0.03em;
}
.ops {
  display: flex;
  gap: 8px;
}
</style>
