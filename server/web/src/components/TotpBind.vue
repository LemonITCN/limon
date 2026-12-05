<script setup lang="ts">
import { onMounted, ref, watch } from 'vue'
import QRCode from 'qrcode'
import CopyField from '@/components/CopyField.vue'

// 绑定两步验证：二维码 + 密钥文本 + 输入 6 位验证码
const props = defineProps<{ secret: string; otpauthUrl: string; loading?: boolean; error?: string }>()
const emit = defineEmits<{ submit: [code: string] }>()
const qr = ref('')
const code = ref('')

async function draw() {
  try {
    qr.value = await QRCode.toDataURL(props.otpauthUrl, { margin: 1, width: 200, errorCorrectionLevel: 'M', color: { dark: '#1F2328', light: '#FFFFFF' } })
  } catch {
    qr.value = ''
  }
}
onMounted(draw)
watch(() => props.otpauthUrl, draw)

function submit() {
  const c = code.value.replace(/\s/g, '')
  if (/^\d{6}$/.test(c)) emit('submit', c)
}
</script>

<template>
  <div class="bind">
    <p class="lead">用身份验证器 App（如 Google Authenticator、1Password、微软验证器）扫描二维码，或手动输入密钥。</p>
    <div class="qr">
      <img v-if="qr" :src="qr" width="200" height="200" alt="两步验证二维码" />
    </div>
    <div class="label">密钥</div>
    <CopyField :value="secret" block />
    <div class="label">验证码</div>
    <a-input
      v-model:value="code"
      size="large"
      :maxlength="6"
      inputmode="numeric"
      autocomplete="one-time-code"
      placeholder="6 位数字"
      class="code"
      :status="error ? 'error' : undefined"
      @press-enter="submit"
    />
    <div v-if="error" class="err">{{ error }}</div>
    <a-button type="primary" size="large" block :loading="loading" :disabled="!/^\d{6}$/.test(code.trim())" @click="submit">验证并绑定</a-button>
  </div>
</template>

<style scoped>
.bind {
  display: flex;
  flex-direction: column;
  gap: 10px;
}
.lead {
  margin: 0 0 4px;
  color: var(--lm-text-2);
  font-size: 13px;
  line-height: 1.6;
}
.qr {
  display: flex;
  justify-content: center;
  padding: 6px 0;
}
.qr img {
  border-radius: 10px;
  border: 1px solid var(--lm-border);
  background: #fff;
}
.label {
  font-size: 13px;
  color: var(--lm-text-2);
  margin-top: 4px;
}
.code {
  font-family: var(--lm-mono);
}
.code:not(:placeholder-shown) {
  letter-spacing: 0.3em;
}
.err {
  color: var(--lm-danger);
  font-size: 13px;
}
</style>
