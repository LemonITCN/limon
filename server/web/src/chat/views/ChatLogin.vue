<script setup lang="ts">
import { computed, nextTick, onMounted, reactive, ref } from 'vue'
import { useRoute, useRouter } from 'vue-router'
import { setCsrf } from '@/api/http'
import { errorText } from '@/api'
import InfoTip from '@/components/InfoTip.vue'
import Mascot from '../components/Mascot.vue'
import * as api from '../api'
import { chat, resetChat, restore, setMe } from '../store'
import { deviceName } from '../util'
import { toast } from '@/utils/feedback'

// 网页聊天登录（docs/ui.md 3.1）：用户名密码 → 需要时输入验证码 → 被要求时先改密码。
const route = useRoute()
const router = useRouter()
const step = ref<'loading' | 'password' | 'totp' | 'change'>('loading')
const form = reactive({ username: '', password: '', code: '', recovery: false })
const pw = reactive({ old: '', new1: '', new2: '' })
const ticket = ref('')
const busy = ref(false)
const error = ref('')
const fingerprint = ref('')
const codeInput = ref<HTMLInputElement | null>(null)

onMounted(async () => {
  if (await restore()) {
    if (chat.me?.must_change_password) {
      step.value = 'change'
      return
    }
    enter()
    return
  }
  step.value = 'password'
  try {
    fingerprint.value = (await api.setupState()).fingerprint
  } catch {
    /* 忽略 */
  }
})

function enter() {
  const n = route.query.next
  const next = typeof n === 'string' && n.startsWith('/') && !n.startsWith('//') && !n.startsWith('/admin') && !n.startsWith('/login') ? n : '/'
  router.replace(next)
}

async function finish(r: api.LoginResult) {
  if (r.csrf) setCsrf(r.csrf, 'chat')
  try {
    setMe(await api.me())
  } catch (e) {
    error.value = errorText(e)
    return
  }
  if (r.must_change_password || chat.me?.must_change_password) {
    pw.old = form.password
    step.value = 'change'
    form.password = ''
    return
  }
  form.password = ''
  markUnlocked()
  enter()
}

/** 刚输过密码（和验证码）登录：这个标签页不再要求解锁 */
function markUnlocked() {
  try {
    sessionStorage.setItem('limon-web-unlocked', '1')
  } catch {
    /* 忽略 */
  }
}

async function submitPassword() {
  if (!form.username.trim() || !form.password || busy.value) return
  busy.value = true
  error.value = ''
  try {
    const r = await api.login(form.username.trim(), form.password, deviceName())
    if (r.need_totp && r.ticket) {
      ticket.value = r.ticket
      form.code = ''
      step.value = 'totp'
      await nextTick()
      codeInput.value?.focus()
    } else {
      await finish(r)
    }
  } catch (e) {
    error.value = errorText(e)
  } finally {
    busy.value = false
  }
}

async function submitCode() {
  const c = form.code.trim()
  if (!c || busy.value) return
  busy.value = true
  error.value = ''
  try {
    await finish(await api.loginTotp(ticket.value, c))
  } catch (e) {
    error.value = errorText(e)
    form.code = ''
    if (e instanceof Error && /票据|过期|重新登录/.test(e.message)) step.value = 'password'
  } finally {
    busy.value = false
  }
}

function onCodeInput() {
  if (form.recovery) return
  form.code = form.code.replace(/\D/g, '').slice(0, 6)
  if (form.code.length === 6) submitCode()
}

const pwHint = computed(() => {
  if (pw.new1 && pw.new1.length < 10) return '新密码至少 10 位'
  if (pw.new2 && pw.new2 !== pw.new1) return '两次输入的密码不一致'
  if (pw.new1 && pw.old && pw.new1 === pw.old) return '新密码不能和原密码一样'
  return ''
})
const pwOk = computed(() => pw.old && pw.new1.length >= 10 && pw.new1 === pw.new2 && pw.new1 !== pw.old)

async function submitChange() {
  if (!pwOk.value || busy.value) return
  busy.value = true
  error.value = ''
  try {
    await api.changePassword(pw.old, pw.new1)
    toast.success('密码已修改')
    setMe(await api.me())
    markUnlocked()
    enter()
  } catch (e) {
    error.value = errorText(e)
  } finally {
    busy.value = false
  }
}

async function back() {
  if (step.value === 'change') {
    try {
      await api.logout()
    } catch {
      /* 忽略 */
    }
    resetChat()
  }
  step.value = 'password'
  error.value = ''
  form.code = ''
}
</script>

<template>
  <div class="login">
    <div class="box">
      <div class="brand">
        <Mascot :size="88" />
        <div class="name">Limon</div>
      </div>

      <div v-if="step === 'loading'" class="loading"><a-spin /></div>

      <a-form v-else-if="step === 'password'" layout="vertical" class="form" @submit.prevent="submitPassword">
        <a-alert v-if="route.query.expired" type="info" show-icon message="登录已失效，请重新登录" class="gap" />
        <a-form-item label="用户名">
          <a-input v-model:value="form.username" size="large" autocomplete="username" autofocus />
        </a-form-item>
        <a-form-item label="密码">
          <a-input-password v-model:value="form.password" size="large" autocomplete="current-password" @press-enter="submitPassword" />
        </a-form-item>
        <a-alert v-if="error" type="error" :message="error" show-icon class="gap" />
        <a-button type="primary" size="large" block html-type="submit" :loading="busy" :disabled="!form.username.trim() || !form.password">登录</a-button>
      </a-form>

      <a-form v-else-if="step === 'totp'" layout="vertical" class="form" @submit.prevent="submitCode">
        <div class="step-title">两步验证</div>
        <a-form-item :label="form.recovery ? '恢复码' : '验证器里的 6 位验证码'">
          <input
            ref="codeInput"
            v-model="form.code"
            class="code-input"
            :class="{ recovery: form.recovery }"
            :inputmode="form.recovery ? 'text' : 'numeric'"
            autocomplete="one-time-code"
            :maxlength="form.recovery ? 40 : 6"
            :placeholder="form.recovery ? '恢复码' : '000000'"
            @input="onCodeInput"
          />
        </a-form-item>
        <a-alert v-if="error" type="error" :message="error" show-icon class="gap" />
        <a-button type="primary" size="large" block html-type="submit" :loading="busy" :disabled="!form.code.trim()">验证</a-button>
        <div class="links">
          <a @click="(form.recovery = !form.recovery), (form.code = ''), (error = '')">{{ form.recovery ? '使用验证码' : '使用恢复码' }}</a>
          <a @click="back">换个账号</a>
        </div>
      </a-form>

      <a-form v-else layout="vertical" class="form" @submit.prevent="submitChange">
        <div class="step-title">
          设置新密码
          <InfoTip text="管理员为你设置了初始密码或重置过密码，改成只有你知道的新密码后才能继续使用。改密码后其他设备上的登录会失效。" />
        </div>
        <a-form-item label="原密码">
          <a-input-password v-model:value="pw.old" size="large" autocomplete="current-password" />
        </a-form-item>
        <a-form-item label="新密码">
          <a-input-password v-model:value="pw.new1" size="large" autocomplete="new-password" placeholder="至少 10 位" />
        </a-form-item>
        <a-form-item label="确认新密码" :validate-status="pwHint ? 'error' : undefined" :help="pwHint || undefined">
          <a-input-password v-model:value="pw.new2" size="large" autocomplete="new-password" @press-enter="submitChange" />
        </a-form-item>
        <a-alert v-if="error" type="error" :message="error" show-icon class="gap" />
        <a-button type="primary" size="large" block html-type="submit" :loading="busy" :disabled="!pwOk">保存并继续</a-button>
        <div class="links"><a @click="back">退出登录</a></div>
      </a-form>

      <div v-if="fingerprint && step === 'password'" class="fp">
        证书指纹
        <InfoTip :width="360">
          浏览器提示证书不受信任时，请核对这里的指纹与管理员给你的服务器地址里 # 后面的指纹一致，确认连的是自己的服务器。
          <code class="fp-val">{{ fingerprint }}</code>
        </InfoTip>
      </div>
    </div>
  </div>
</template>

<style scoped>
.login {
  min-height: 100vh;
  min-height: 100dvh;
  display: flex;
  justify-content: center;
  align-items: flex-start;
  padding: 9vh 20px 40px;
  background: var(--ch-main);
}
.box {
  width: 100%;
  max-width: 360px;
}
.brand {
  display: flex;
  flex-direction: column;
  align-items: center;
  gap: 8px;
  margin-bottom: 28px;
}
.name {
  font-size: 22px;
  font-weight: 700;
  letter-spacing: -0.01em;
}
.loading {
  display: flex;
  justify-content: center;
  padding: 40px 0;
}
.step-title {
  font-size: 16px;
  font-weight: 600;
  margin-bottom: 14px;
  display: flex;
  align-items: center;
  gap: 4px;
}
.gap {
  margin-bottom: 14px;
}
.code-input {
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
.code-input.recovery {
  font-size: 16px;
  letter-spacing: 0.05em;
}
.code-input:focus {
  border-color: var(--lm-accent);
  box-shadow: 0 0 0 2px var(--lm-accent-bg);
}
.code-input::placeholder {
  color: var(--lm-text-3);
}
.links {
  display: flex;
  justify-content: space-between;
  margin-top: 14px;
  font-size: 13px;
}
.links a {
  color: var(--lm-text-2);
  cursor: pointer;
}
.links a:hover {
  color: var(--lm-text);
}
.fp {
  margin-top: 28px;
  text-align: center;
  font-size: 12px;
  color: var(--lm-text-3);
}
.fp-val {
  display: block;
  margin-top: 8px;
  font-family: var(--lm-mono);
  font-size: 11.5px;
  word-break: break-all;
}
</style>
