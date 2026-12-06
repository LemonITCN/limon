<script setup lang="ts">
import { computed, reactive } from 'vue'
import { useRouter } from 'vue-router'
import * as api from '@/api'
import AuthShell from '@/components/AuthShell.vue'
import { clearSession, session } from '@/stores/session'
import { toast } from '@/utils/feedback'

// 管理员密码被重置后：必须先改密码才能使用后台
const router = useRouter()
const form = reactive({ old: '', new1: '', new2: '', busy: false, error: '' })

const hint = computed(() => {
  if (form.new1 && form.new1.length < 10) return '新密码至少 10 位'
  if (form.new2 && form.new2 !== form.new1) return '两次输入的密码不一致'
  if (form.new1 && form.old && form.new1 === form.old) return '新密码不能与原密码相同'
  return ''
})
const ok = computed(() => form.old && form.new1.length >= 10 && form.new1 === form.new2 && form.new1 !== form.old)

async function submit() {
  if (!ok.value) return
  form.busy = true
  form.error = ''
  try {
    await api.changePassword(form.old, form.new1, true)
    session.mustChange = false
    toast.success('密码已修改')
    router.replace('/admin')
  } catch (e) {
    form.error = api.errorText(e)
  } finally {
    form.busy = false
  }
}

async function logout() {
  try {
    await api.logout()
  } catch {
    /* 忽略 */
  }
  clearSession()
  router.replace({ name: 'login' })
}
</script>

<template>
  <AuthShell title="修改密码">
    <a-alert type="info" show-icon message="管理员重置了你的密码，请先设置新密码再使用后台。" class="gap" />
    <a-form layout="vertical" @submit.prevent="submit">
      <a-form-item label="原密码（管理员给你的密码）">
        <a-input-password v-model:value="form.old" size="large" autocomplete="current-password" />
      </a-form-item>
      <a-form-item label="新密码">
        <a-input-password v-model:value="form.new1" size="large" autocomplete="new-password" placeholder="至少 10 位" />
      </a-form-item>
      <a-form-item label="确认新密码" :validate-status="hint ? 'error' : undefined" :help="hint || undefined">
        <a-input-password v-model:value="form.new2" size="large" autocomplete="new-password" @press-enter="submit" />
      </a-form-item>
      <a-alert v-if="form.error" type="error" :message="form.error" show-icon class="gap" />
      <a-button type="primary" size="large" block html-type="submit" :loading="form.busy" :disabled="!ok">修改并进入后台</a-button>
      <a-button type="link" block class="back" @click="logout">退出登录</a-button>
    </a-form>
  </AuthShell>
</template>

<style scoped>
.gap {
  margin-bottom: 14px;
}
.back {
  margin-top: 6px;
}
</style>
