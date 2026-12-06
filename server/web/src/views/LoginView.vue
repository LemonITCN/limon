<script setup lang="ts">
import { onMounted, reactive, ref } from 'vue'
import { useRoute, useRouter } from 'vue-router'
import * as api from '@/api'
import AuthShell from '@/components/AuthShell.vue'
import TotpBind from '@/components/TotpBind.vue'
import RecoveryCodes from '@/components/RecoveryCodes.vue'
import { restoreSession, setSession } from '@/stores/session'

const route = useRoute()
const router = useRouter()
const step = ref<'password' | 'code' | 'bind' | 'codes'>('password')
const form = reactive({ username: '', password: '', code: '' })
const busy = ref(false)
const error = ref('')
const fingerprint = ref('')
const needsSetup = ref(false)
const ticket = ref('')
const bind = ref<{ secret: string; otpauth_url: string } | null>(null)
const codes = ref<string[]>([])

onMounted(async () => {
  if (await restoreSession()) {
    enter()
    return
  }
  try {
    const s = await api.setupState()
    fingerprint.value = s.fingerprint
    needsSetup.value = s.needs_setup
  } catch {
    /* 忽略 */
  }
})

function enter() {
  const next = typeof route.query.next === 'string' && route.query.next.startsWith('/admin') ? route.query.next : '/admin'
  router.replace(next)
}

async function submitPassword() {
  if (!form.username.trim() || !form.password) return
  busy.value = true
  error.value = ''
  try {
    const r = await api.login(form.username.trim(), form.password)
    ticket.value = r.ticket
    form.password = ''
    if (r.bind && r.secret && r.otpauth_url) {
      bind.value = { secret: r.secret, otpauth_url: r.otpauth_url }
      step.value = 'bind'
    } else {
      step.value = 'code'
    }
  } catch (e) {
    error.value = api.errorText(e)
  } finally {
    busy.value = false
  }
}

async function submitCode(code?: string) {
  const c = (code ?? form.code).trim()
  if (!c) return
  busy.value = true
  error.value = ''
  try {
    const r = await api.loginTotp(ticket.value, c)
    setSession(r.user, r.csrf, !!r.must_change_password)
    if (r.recovery_codes?.length) {
      codes.value = r.recovery_codes
      step.value = 'codes'
    } else {
      enter()
    }
  } catch (e) {
    error.value = api.errorText(e)
    if (e instanceof api.ApiError && (e.status === 401 || /票据|过期|重新登录/.test(e.message))) {
      step.value = 'password'
    }
  } finally {
    busy.value = false
  }
}

function back() {
  step.value = 'password'
  form.code = ''
  error.value = ''
}
</script>

<template>
  <AuthShell :title="step === 'bind' ? '绑定两步验证' : step === 'codes' ? '保存恢复码' : '登录'" :fingerprint="fingerprint">
    <a-alert v-if="route.query.expired" type="info" show-icon message="登录已过期，请重新登录" class="gap" />
    <a-alert v-if="needsSetup" type="warning" show-icon message="服务器还没有初始化" description="请用服务器启动时打印的初始化网址打开初始化页。" class="gap" />

    <a-form v-if="step === 'password'" layout="vertical" @submit.prevent="submitPassword">
      <a-form-item label="用户名">
        <a-input v-model:value="form.username" size="large" autocomplete="username" autofocus />
      </a-form-item>
      <a-form-item label="密码">
        <a-input-password v-model:value="form.password" size="large" autocomplete="current-password" @press-enter="submitPassword" />
      </a-form-item>
      <a-alert v-if="error" type="error" :message="error" show-icon class="gap" />
      <a-button type="primary" size="large" block html-type="submit" :loading="busy" :disabled="!form.username.trim() || !form.password">继续</a-button>
    </a-form>

    <a-form v-else-if="step === 'code'" layout="vertical" @submit.prevent="submitCode()">
      <a-form-item label="验证码">
        <a-input
          v-model:value="form.code"
          size="large"
          autocomplete="one-time-code"
          placeholder="身份验证器里的 6 位数字，或恢复码"
          class="code"
          autofocus
          @press-enter="submitCode()"
        />
      </a-form-item>
      <a-alert v-if="error" type="error" :message="error" show-icon class="gap" />
      <a-button type="primary" size="large" block html-type="submit" :loading="busy" :disabled="!form.code.trim()">登录</a-button>
      <a-button type="link" block class="back" @click="back">换个账号</a-button>
    </a-form>

    <template v-else-if="step === 'bind' && bind">
      <a-alert type="info" show-icon message="这个管理员账号还没有绑定两步验证，绑定后才能登录后台。" class="gap" />
      <TotpBind :secret="bind.secret" :otpauth-url="bind.otpauth_url" :loading="busy" :error="error" @submit="submitCode" />
    </template>

    <RecoveryCodes v-else-if="step === 'codes'" :codes="codes" @done="enter" />
  </AuthShell>
</template>

<style scoped>
.gap {
  margin-bottom: 14px;
}
.code {
  font-family: var(--lm-mono);
}
.back {
  margin-top: 6px;
}
</style>
