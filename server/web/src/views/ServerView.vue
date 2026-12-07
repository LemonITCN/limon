<script setup lang="ts">
import { computed, onMounted, reactive, ref } from 'vue'
import { ArrowUpCircle } from 'lucide-vue-next'
import * as api from '@/api'
import CopyField from '@/components/CopyField.vue'
import InfoTip from '@/components/InfoTip.vue'
import RecoveryCodes from '@/components/RecoveryCodes.vue'
import { session } from '@/stores/session'
import { confirm, toast } from '@/utils/feedback'

const info = ref<api.ServerInfo | null>(null)
const loading = ref(false)

async function load() {
  loading.value = true
  try {
    info.value = await api.serverInfo()
  } catch {
    /* 已统一提示 */
  } finally {
    loading.value = false
  }
}
onMounted(load)

const hasUpdate = computed(() => !!info.value?.latest_version && info.value.latest_version !== info.value.version)
const updating = ref(false)
async function upgrade() {
  if (!(await confirm({ title: `升级服务器到 v${info.value?.latest_version}？`, content: '升级完成后服务会自动重启，正在运行的会话会被中断。', okText: '升级' }))) return
  updating.value = true
  try {
    toast.success((await api.serverUpdate()).message)
  } catch {
    /* 已统一提示 */
  } finally {
    updating.value = false
  }
}

// ---------- 改密码 ----------
const pw = reactive({ old: '', new1: '', new2: '', busy: false })
const pwError = computed(() => {
  if (pw.new1 && pw.new1.length < 10) return '新密码至少 10 位'
  if (pw.new2 && pw.new2 !== pw.new1) return '两次输入的密码不一致'
  return ''
})
async function changePw() {
  if (!pw.old || pw.new1.length < 10 || pw.new1 !== pw.new2) return
  pw.busy = true
  try {
    await api.changePassword(pw.old, pw.new1)
    toast.success('密码已修改')
    Object.assign(pw, { old: '', new1: '', new2: '' })
  } catch {
    /* 已统一提示 */
  } finally {
    pw.busy = false
  }
}

// ---------- 恢复码 ----------
const codes = ref<string[] | null>(null)
const regen = ref(false)
async function regenerate() {
  if (!(await confirm({ title: '重新生成恢复码？', content: '旧的恢复码会全部作废。', okText: '重新生成' }))) return
  regen.value = true
  try {
    codes.value = (await api.newRecoveryCodes()).recovery_codes
  } catch {
    /* 已统一提示 */
  } finally {
    regen.value = false
  }
}
</script>

<template>
  <div class="page">
    <div class="page-head"><h1>服务器与账号</h1></div>

    <section class="panel">
      <div class="panel-head">
        服务器信息
        <div class="spacer" />
        <a-button v-if="hasUpdate" type="primary" size="small" :loading="updating" @click="upgrade"><ArrowUpCircle :size="14" /><span>升级到 v{{ info?.latest_version }}</span></a-button>
      </div>
      <a-spin :spinning="loading && !info">
        <div v-if="info" class="rows">
          <div class="row">
            <label>版本</label>
            <span class="mono">v{{ info.version }}</span>
            <span v-if="!hasUpdate && info.latest_version" class="secondary">已是最新</span>
            <span v-if="info.update_error" class="err">检查更新失败：{{ info.update_error }}</span>
          </div>
          <div class="row">
            <label>客户端地址 <InfoTip text="在 Limon 客户端里填这个地址。自签证书时地址末尾带证书指纹，客户端只认这张证书。" /></label>
            <div class="grow"><CopyField :value="info.client_address" block /></div>
          </div>
          <div v-if="info.behind_proxy" class="row">
            <label>HTTPS <InfoTip text="反向代理模式：服务器明文监听，HTTPS 与证书由前面的 Nginx 等提供，证书续期不用动服务器。在服务器交互菜单「系统服务 → 修改服务参数」的「TLS 证书」一步切换。" /></label>
            <span>由反向代理提供</span>
          </div>
          <div v-else class="row">
            <label>证书指纹 <InfoTip :text="info.self_signed ? '自签证书（SHA-256）。浏览器提示证书不受信任时核对这里。' : '正规证书（SHA-256）。'" /></label>
            <div class="grow"><CopyField :value="info.fingerprint" block /></div>
          </div>
          <div class="row">
            <label>端口</label>
            <span class="mono">{{ info.port }}</span>
            <span v-if="info.public_port !== info.port" class="secondary">对外 {{ info.public_port }}</span>
          </div>
          <div class="row">
            <label>数据目录</label>
            <code class="mono secondary">{{ info.data_dir }}</code>
          </div>
        </div>
      </a-spin>
    </section>

    <section class="panel">
      <div class="panel-head">我的账号 <span class="secondary uname">{{ session.user?.username }}</span></div>
      <div class="rows">
        <div class="row">
          <label>原密码</label>
          <a-input-password v-model:value="pw.old" autocomplete="current-password" style="width: 260px" />
        </div>
        <div class="row">
          <label>新密码</label>
          <a-input-password v-model:value="pw.new1" autocomplete="new-password" placeholder="至少 10 位" style="width: 260px" />
        </div>
        <div class="row">
          <label>确认新密码</label>
          <a-input-password v-model:value="pw.new2" autocomplete="new-password" style="width: 260px" @press-enter="changePw" />
          <span v-if="pwError" class="err">{{ pwError }}</span>
        </div>
        <div class="row">
          <label />
          <a-button type="primary" :loading="pw.busy" :disabled="!pw.old || pw.new1.length < 10 || pw.new1 !== pw.new2" @click="changePw">修改密码</a-button>
        </div>
        <a-divider class="div" />
        <div class="row">
          <label>恢复码 <InfoTip text="手机丢失时可以用恢复码代替验证码登录后台。" /></label>
          <a-button :loading="regen" @click="regenerate">重新生成恢复码</a-button>
        </div>
      </div>
    </section>

    <a-modal :open="!!codes" title="新的恢复码" :footer="null" :closable="false" :mask-closable="false" :width="440">
      <RecoveryCodes v-if="codes" :codes="codes" ok-text="完成" @done="codes = null" />
    </a-modal>
  </div>
</template>

<style scoped>
.panel {
  max-width: 880px;
}
.grow {
  flex: 1;
  min-width: 260px;
  max-width: 620px;
}
.err {
  color: var(--lm-danger);
  font-size: 13px;
}
.uname {
  font-weight: 400;
  font-size: 13px;
}
.div {
  margin: 4px 0;
}
</style>
