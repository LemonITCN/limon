<script setup lang="ts">
import { nextTick, onMounted, ref } from 'vue'
import { useRouter } from 'vue-router'
import { errorText } from '@/api'
import Mascot from './Mascot.vue'
import * as api from '../api'
import { chat, connect, loadBasics, resetChat, setMe } from '../store'

// 解锁（docs/ui.md 3.2）：两步验证模式为「每次进入」时，闲置超时或重新打开网页后要输验证码。网页没有生物识别，只用验证码。
const router = useRouter()
const code = ref('')
const busy = ref(false)
const error = ref('')
const input = ref<HTMLInputElement | null>(null)

onMounted(async () => {
  await nextTick()
  input.value?.focus()
})

async function submit() {
  const c = code.value.trim()
  if (!c || busy.value) return
  busy.value = true
  error.value = ''
  try {
    await api.unlock(c)
    setMe(await api.me())
    chat.locked = false
    code.value = ''
    connect()
    loadBasics()
  } catch (e) {
    error.value = errorText(e)
    code.value = ''
  } finally {
    busy.value = false
  }
}

function onInput() {
  code.value = code.value.replace(/\D/g, '').slice(0, 6)
  if (code.value.length === 6) submit()
}

async function logout() {
  try {
    await api.logout()
  } catch {
    /* 忽略 */
  }
  resetChat()
  router.replace('/login')
}
</script>

<template>
  <div class="unlock">
    <div class="box">
      <Mascot :size="72" />
      <div class="who">{{ chat.me?.user.display_name || chat.me?.user.username }}</div>
      <div class="hint">输入验证器里的 6 位验证码解锁</div>
      <input ref="input" v-model="code" class="code" inputmode="numeric" autocomplete="one-time-code" maxlength="6" placeholder="000000" @input="onInput" @keydown.enter="submit" />
      <div v-if="error" class="err">{{ error }}</div>
      <a-button type="primary" size="large" block :loading="busy" :disabled="code.length !== 6" @click="submit">解锁</a-button>
      <a class="out" @click="logout">退出登录</a>
    </div>
  </div>
</template>

<style scoped>
.unlock {
  position: fixed;
  inset: 0;
  z-index: 2000;
  display: flex;
  align-items: center;
  justify-content: center;
  padding: 20px;
  background: color-mix(in srgb, var(--ch-main) 92%, transparent);
  backdrop-filter: blur(14px);
}
.box {
  width: 100%;
  max-width: 320px;
  display: flex;
  flex-direction: column;
  align-items: center;
  gap: 12px;  animation: unlock-rise 0.22s cubic-bezier(0.215, 0.61, 0.355, 1);
}
@keyframes unlock-rise {
  from {
    opacity: 0;
    transform: translateY(8px) scale(0.98);
  }
}
@media (prefers-reduced-motion: reduce) {
  .box {
    animation: none;
  }
}
.who {
  font-size: 18px;
  font-weight: 650;
}
.hint {
  font-size: 13px;
  color: var(--lm-text-2);
}
.code {
  width: 100%;
  height: 48px;
  border: 1px solid var(--lm-border);
  border-radius: 10px;
  background: var(--lm-surface);
  color: var(--lm-text);
  font-family: var(--lm-mono);
  font-size: 24px;
  letter-spacing: 0.45em;
  text-align: center;
  outline: none;
}
.code:focus {
  border-color: var(--lm-accent);
}
.err {
  color: var(--lm-danger);
  font-size: 13px;
}
.out {
  font-size: 13px;
  color: var(--lm-text-2);
  cursor: pointer;
  margin-top: 4px;
}
</style>
