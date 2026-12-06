<script setup lang="ts">
import { computed, onMounted, reactive, ref } from 'vue'
import { useRouter } from 'vue-router'
import * as api from '@/api'
import AuthShell from '@/components/AuthShell.vue'
import TotpBind from '@/components/TotpBind.vue'
import RecoveryCodes from '@/components/RecoveryCodes.vue'
import { setSession } from '@/stores/session'

const router = useRouter()
const step = ref<'loading' | 'account' | 'totp' | 'codes' | 'notoken'>('loading')
const fingerprint = ref('')
const token = ref('')
const form = reactive({ username: 'admin', password: '', confirm: '' })
const busy = ref(false)
const error = ref('')
const bind = ref<api.TotpBind | null>(null)
const codes = ref<string[]>([])

onMounted(async () => {
  // 令牌放在 #片段里，不会发给服务器日志；读出后从地址栏去掉
  token.value = decodeURIComponent(location.hash.replace(/^#/, '')).trim()
  if (token.value) history.replaceState(null, '', location.pathname)
  try {
    const s = await api.setupState()
    fingerprint.value = s.fingerprint
    if (!s.needs_setup) {
      router.replace({ name: 'login' })
      return
    }
  } catch (e) {
    error.value = api.errorText(e)
  }
  step.value = token.value ? 'account' : 'notoken'
})

const pwError = computed(() => {
  if (form.password && form.password.length < 10) return '密码至少 10 位'
  if (form.confirm && form.confirm !== form.password) return '两次输入的密码不一致'
  return ''
})
const canCreate = computed(() => /^[A-Za-z0-9._-]{3,32}$/.test(form.username.trim()) && form.password.length >= 10 && form.password === form.confirm)

async function create() {
  if (!canCreate.value) return
  busy.value = true
  error.value = ''
  try {
    bind.value = await api.setupAdmin(token.value, form.username.trim(), form.password)
    step.value = 'totp'
  } catch (e) {
    error.value = api.errorText(e)
  } finally {
    busy.value = false
  }
}

async function verify(code: string) {
  if (!bind.value) return
  busy.value = true
  error.value = ''
  try {
    const r = await api.setupTotp(bind.value.ticket, code)
    setSession(r.user, r.csrf, !!r.must_change_password)
    codes.value = r.recovery_codes ?? []
    step.value = 'codes'
  } catch (e) {
    error.value = api.errorText(e)
  } finally {
    busy.value = false
  }
}
</script>

<template>
  <AuthShell :title="step === 'totp' ? '绑定两步验证' : step === 'codes' ? '保存恢复码' : '初始化服务器'" :fingerprint="fingerprint">
    <div v-if="step === 'loading'" class="center"><a-spin /></div>

    <a-result v-else-if="step === 'notoken'" status="warning" title="缺少初始化令牌" sub-title="请用服务器启动时打印的初始化网址打开本页（网址末尾 # 后面是令牌）。在服务器上运行 limon-server status 可以再次查看。" />

    <a-form v-else-if="step === 'account'" layout="vertical" @submit.prevent="create">
      <a-form-item label="管理员用户名">
        <a-input v-model:value="form.username" size="large" autocomplete="username" :maxlength="32" />
      </a-form-item>
      <a-form-item label="密码">
        <a-input-password v-model:value="form.password" size="large" autocomplete="new-password" placeholder="至少 10 位" />
      </a-form-item>
      <a-form-item label="确认密码" :validate-status="pwError ? 'error' : undefined" :help="pwError || undefined">
        <a-input-password v-model:value="form.confirm" size="large" autocomplete="new-password" @press-enter="create" />
      </a-form-item>
      <a-alert v-if="error" type="error" :message="error" show-icon class="err" />
      <a-button type="primary" size="large" block html-type="submit" :loading="busy" :disabled="!canCreate">下一步</a-button>
    </a-form>

    <TotpBind v-else-if="step === 'totp' && bind" :secret="bind.secret" :otpauth-url="bind.otpauth_url" :loading="busy" :error="error" @submit="verify" />

    <RecoveryCodes v-else-if="step === 'codes'" :codes="codes" @done="router.replace('/admin')" />
  </AuthShell>
</template>

<style scoped>
.center {
  display: flex;
  justify-content: center;
  padding: 30px 0;
}
.err {
  margin-bottom: 14px;
}
</style>
