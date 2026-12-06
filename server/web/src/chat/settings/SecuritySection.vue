<script setup lang="ts">
import { computed, onMounted, reactive, ref } from 'vue'
import { Globe, Laptop, Smartphone } from 'lucide-vue-next'
import { errorText } from '@/api'
import InfoTip from '@/components/InfoTip.vue'
import TotpBind from '@/components/TotpBind.vue'
import RecoveryCodes from '@/components/RecoveryCodes.vue'
import * as api from '../api'
import { chat, refreshMe } from '../store'
import { timeLabel } from '../util'
import { confirm, toast } from '@/utils/feedback'

// 安全：两步验证（启用 / 停用、验证时机、闲置多久重新验证）与登录的设备
const sec = computed(() => chat.me?.security)

// ---------- 启用 ----------
const en = reactive({ open: false, step: 'bind' as 'bind' | 'codes', secret: '', url: '', busy: false, error: '', codes: [] as string[] })
async function startEnable() {
  try {
    const r = await api.totpSetup()
    Object.assign(en, { open: true, step: 'bind', secret: r.secret, url: r.otpauth_url, busy: false, error: '', codes: [] })
  } catch {
    /* 已统一提示 */
  }
}
async function confirmEnable(code: string) {
  en.busy = true
  en.error = ''
  try {
    const r = await api.totpEnable(code)
    en.codes = r.recovery_codes
    en.step = 'codes'
    refreshMe()
  } catch (e) {
    en.error = errorText(e)
  } finally {
    en.busy = false
  }
}

// ---------- 停用 ----------
const dis = reactive({ open: false, password: '', code: '', busy: false, error: '' })
async function doDisable() {
  dis.busy = true
  dis.error = ''
  try {
    await api.totpDisable(dis.password, dis.code.trim())
    dis.open = false
    toast.success('已停用两步验证')
    refreshMe()
  } catch (e) {
    dis.error = errorText(e)
  } finally {
    dis.busy = false
  }
}

// ---------- 验证时机 ----------
async function putSec(mode: api.TwofaMode, lockAfter?: number) {
  const s = sec.value
  if (!s) return
  try {
    await api.putSecurity({ twofa_mode: mode, launch_method: s.launch_method, lock_after_s: lockAfter ?? s.lock_after_s })
    await refreshMe()
  } catch {
    /* 已统一提示 */
  }
}
const LOCK_OPTIONS = [60, 300, 900, 3600].map((v) => ({ value: v, label: `${v / 60} 分钟` }))

// ---------- 登录的设备 ----------
const devices = ref<api.TokenInfo[]>([])
async function loadDevices() {
  try {
    devices.value = await api.tokens()
  } catch {
    /* 已统一提示 */
  }
}
onMounted(loadDevices)
function devIcon(p: string) {
  if (p === 'web') return Globe
  if (['ios', 'android', 'harmony'].includes(p)) return Smartphone
  return Laptop
}
const PLATFORM: Record<string, string> = { web: '网页', macos: 'macOS', windows: 'Windows', linux: 'Linux', ios: 'iOS', android: '安卓', harmony: '鸿蒙' }
async function revoke(d: api.TokenInfo) {
  if (!(await confirm({ title: `注销「${d.device_name || '未知设备'}」？`, content: '那台设备需要重新登录。', okText: '注销', danger: true }))) return
  try {
    await api.deleteToken(d.id)
    toast.success('已注销')
    loadDevices()
  } catch {
    /* 已统一提示 */
  }
}
</script>

<template>
  <div>
    <h2 class="ch-h2">安全</h2>
    <div class="ch-card-title">两步验证</div>
    <div class="ch-card">
      <div class="ch-row">
        <div class="lbl">
          两步验证
          <div class="sub">{{ sec?.totp_enabled ? '已启用' : '未启用' }}</div>
        </div>
        <a-button v-if="sec?.totp_enabled" danger @click="Object.assign(dis, { open: true, password: '', code: '', error: '' })">停用</a-button>
        <a-button v-else type="primary" @click="startEnable">启用</a-button>
      </div>
      <div class="ch-row">
        <div class="lbl">
          验证时机
          <InfoTip text="登录时：只在登录时要验证码。每次进入：打开网页或闲置超过设定时间后，要输验证码解锁（网页只能用验证码，生物识别在客户端里使用）。" />
        </div>
        <a-radio-group :value="sec?.twofa_mode" option-type="button" :disabled="!sec?.totp_enabled" @update:value="(v: api.TwofaMode) => putSec(v)">
          <a-radio-button value="off">关闭</a-radio-button>
          <a-radio-button value="login">登录时</a-radio-button>
          <a-radio-button value="launch">每次进入</a-radio-button>
        </a-radio-group>
      </div>
      <div v-if="sec?.twofa_mode === 'launch'" class="ch-row">
        <div class="lbl">离开多久后要重新验证</div>
        <a-select :value="sec.lock_after_s" :options="LOCK_OPTIONS" style="width: 120px" @update:value="(v: unknown) => putSec('launch', Number(v))" />
      </div>
    </div>

    <div class="ch-card-title">登录的设备</div>
    <div class="ch-card">
      <div v-for="d in devices" :key="d.id" class="ch-row">
        <component :is="devIcon(d.platform)" :size="18" class="dic" />
        <div class="lbl">
          {{ d.device_name || '未知设备' }}
          <span v-if="d.current" class="cur">本机</span>
          <div class="sub">{{ PLATFORM[d.platform] ?? d.platform }} · {{ d.last_ip || '—' }} · 最近 {{ timeLabel(d.last_seen) }}</div>
        </div>
        <a-button v-if="!d.current" size="small" @click="revoke(d)">注销</a-button>
      </div>
      <div v-if="!devices.length" class="ch-row"><span class="secondary">正在加载…</span></div>
    </div>

    <a-modal v-model:open="en.open" :title="en.step === 'bind' ? '启用两步验证' : '保存恢复码'" :width="420" :footer="null" :mask-closable="false" destroy-on-hidden>
      <TotpBind v-if="en.step === 'bind'" :secret="en.secret" :otpauth-url="en.url" :loading="en.busy" :error="en.error" @submit="confirmEnable" />
      <RecoveryCodes v-else :codes="en.codes" ok-text="完成" file-title="Limon 恢复码" @done="en.open = false" />
    </a-modal>

    <a-modal v-model:open="dis.open" title="停用两步验证" :width="400" :footer="null" destroy-on-hidden>
      <p class="secondary">停用后登录只需要密码，「每次进入」验证也会关闭。</p>
      <a-form layout="vertical" @submit.prevent="doDisable">
        <a-form-item label="密码"><a-input-password v-model:value="dis.password" autocomplete="current-password" /></a-form-item>
        <a-form-item label="验证码"><a-input v-model:value="dis.code" inputmode="numeric" autocomplete="one-time-code" placeholder="6 位数字或恢复码" /></a-form-item>
        <a-alert v-if="dis.error" type="error" :message="dis.error" show-icon style="margin-bottom: 14px" />
        <div class="foot">
          <a-button @click="dis.open = false">取消</a-button>
          <a-button type="primary" danger html-type="submit" :loading="dis.busy" :disabled="!dis.password || !dis.code.trim()">停用</a-button>
        </div>
      </a-form>
    </a-modal>
  </div>
</template>

<style scoped>
.dic {
  color: var(--lm-text-2);
  flex: none;
}
.cur {
  margin-left: 6px;
  font-size: 11px;
  padding: 0 6px;
  border-radius: 5px;
  background: var(--lm-accent-bg);
  color: var(--lm-accent-text);
  line-height: 18px;
}
.foot {
  display: flex;
  justify-content: flex-end;
  gap: 8px;
}
</style>
