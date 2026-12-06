<script setup lang="ts">
import { onMounted, ref } from 'vue'
import * as api from '../api'
import { chat, chatPrefs, savePrefs } from '../store'
import { toast } from '@/utils/feedback'

// 通知：浏览器系统通知（本机）与邮件通知（按种类）
const prefs = ref<api.NotifyPrefs | null>(null)
onMounted(async () => {
  try {
    prefs.value = await api.notifyPrefs()
  } catch {
    /* 已统一提示 */
  }
})
async function put() {
  if (!prefs.value) return
  try {
    await api.putNotifyPrefs(prefs.value)
  } catch {
    /* 已统一提示 */
  }
}
const supported = 'Notification' in window
async function setSystem(v: boolean) {
  if (v && supported && Notification.permission !== 'granted') {
    const p = await Notification.requestPermission()
    if (p !== 'granted') {
      toast.warning('浏览器没有允许通知')
      chatPrefs.systemNotify = false
      savePrefs()
      return
    }
  }
  chatPrefs.systemNotify = v
  savePrefs()
}
const KINDS: { key: keyof api.NotifyPrefs['email']; label: string }[] = [
  { key: 'task_done', label: '定时任务完成' },
  { key: 'task_failed', label: '定时任务失败' },
  { key: 'confirm', label: '需要确认' },
  { key: 'session_error', label: '会话出错' },
]
</script>

<template>
  <div>
    <h2 class="ch-h2">通知</h2>
    <div class="ch-card">
      <div class="ch-row">
        <div class="lbl">浏览器通知<div class="sub">网页在后台时用系统通知提醒（只对这个浏览器生效）</div></div>
        <a-switch :checked="chatPrefs.systemNotify" :disabled="!supported" @change="(v: unknown) => setSystem(!!v)" />
      </div>
    </div>
    <div class="ch-card-title">邮件通知</div>
    <div v-if="!chat.me?.user.email" class="hint">还没有邮箱，收不到邮件。请在「账号」里填写，或联系管理员。</div>
    <div v-if="prefs" class="ch-card">
      <div v-for="k in KINDS" :key="k.key" class="ch-row">
        <div class="lbl">{{ k.label }}</div>
        <a-switch v-model:checked="prefs.email[k.key]" @change="put" />
      </div>
    </div>
  </div>
</template>

<style scoped>
.hint {
  font-size: 13px;
  color: var(--lm-warning);
  margin-bottom: 8px;
}
</style>
