<script setup lang="ts">
import { computed, reactive, ref, watch } from 'vue'
import { errorText } from '@/api'
import * as api from '../api'
import { chat, setMe } from '../store'
import { toast } from '@/utils/feedback'

// 账号：显示名、用户名、邮箱、修改密码
const form = reactive({ display_name: '', email: '' })
const busy = ref(false)
watch(
  () => chat.me,
  (m) => {
    form.display_name = m?.user.display_name ?? ''
    form.email = m?.user.email ?? ''
  },
  { immediate: true },
)
const dirty = computed(() => form.display_name !== (chat.me?.user.display_name ?? '') || form.email !== (chat.me?.user.email ?? ''))

async function save() {
  busy.value = true
  try {
    const m = await api.patchMe({ display_name: form.display_name.trim(), email: form.email.trim() })
    setMe({ ...m, csrf: undefined })
    toast.success('已保存')
  } catch {
    /* 已统一提示 */
  } finally {
    busy.value = false
  }
}

const pw = reactive({ open: false, old: '', new1: '', new2: '', busy: false, error: '' })
const pwHint = computed(() => {
  if (pw.new1 && pw.new1.length < 10) return '新密码至少 10 位'
  if (pw.new2 && pw.new2 !== pw.new1) return '两次输入的密码不一致'
  return ''
})
const pwOk = computed(() => pw.old && pw.new1.length >= 10 && pw.new1 === pw.new2 && pw.new1 !== pw.old)
function openPw() {
  Object.assign(pw, { open: true, old: '', new1: '', new2: '', busy: false, error: '' })
}
async function savePw() {
  if (!pwOk.value) return
  pw.busy = true
  pw.error = ''
  try {
    await api.changePassword(pw.old, pw.new1)
    pw.open = false
    toast.success('密码已修改，其他设备上的登录已失效')
  } catch (e) {
    pw.error = errorText(e)
  } finally {
    pw.busy = false
  }
}
</script>

<template>
  <div>
    <h2 class="ch-h2">账号</h2>
    <div class="ch-card">
      <div class="ch-row">
        <div class="lbl">用户名</div>
        <span class="secondary">{{ chat.me?.user.username }}</span>
      </div>
      <div class="ch-row">
        <div class="lbl">显示名</div>
        <a-input v-model:value="form.display_name" :maxlength="40" class="ctl" />
      </div>
      <div class="ch-row">
        <div class="lbl">邮箱<div class="sub">用于接收邮件通知</div></div>
        <a-input v-model:value="form.email" type="email" class="ctl" placeholder="name@example.com" />
      </div>
      <div class="ch-row end">
        <a-button type="primary" :disabled="!dirty" :loading="busy" @click="save">保存</a-button>
      </div>
    </div>

    <div class="ch-card">
      <div class="ch-row">
        <div class="lbl">密码</div>
        <a-button @click="openPw">修改密码</a-button>
      </div>
    </div>

    <a-modal v-model:open="pw.open" title="修改密码" :width="420" :footer="null" destroy-on-hidden>
      <a-form layout="vertical" @submit.prevent="savePw">
        <a-form-item label="原密码"><a-input-password v-model:value="pw.old" autocomplete="current-password" /></a-form-item>
        <a-form-item label="新密码"><a-input-password v-model:value="pw.new1" autocomplete="new-password" placeholder="至少 10 位" /></a-form-item>
        <a-form-item label="确认新密码" :validate-status="pwHint ? 'error' : undefined" :help="pwHint || undefined">
          <a-input-password v-model:value="pw.new2" autocomplete="new-password" />
        </a-form-item>
        <a-alert v-if="pw.error" type="error" :message="pw.error" show-icon style="margin-bottom: 14px" />
        <div class="foot">
          <a-button @click="pw.open = false">取消</a-button>
          <a-button type="primary" html-type="submit" :loading="pw.busy" :disabled="!pwOk">保存</a-button>
        </div>
      </a-form>
    </a-modal>
  </div>
</template>

<style scoped>
.ctl {
  max-width: 300px;
}
.end {
  justify-content: flex-end;
}
.foot {
  display: flex;
  justify-content: flex-end;
  gap: 8px;
}
</style>
