<script setup lang="ts">
import { computed, onMounted, reactive, ref } from 'vue'
import { Send } from 'lucide-vue-next'
import * as api from '@/api'
import InfoTip from '@/components/InfoTip.vue'
import { toast } from '@/utils/feedback'
import { bytes } from '@/utils/format'

const loading = ref(false)
const s = ref<api.Settings | null>(null)
const storage = ref<api.Storage | null>(null)
const providers = ref<api.Provider[]>([])

const host = ref('')
const smtp = reactive({ host: '', port: 587, security: 'starttls' as 'starttls' | 'tls' | 'none', username: '', password: '', from: '' })
const retention = reactive<api.Retention>({ mode: 'forever', days: 365, count: 1000, size_gb: 5 })
const imageModel = ref<string | undefined>(undefined)
const misc = reactive({ update_check_hours: 1, audit_retention_days: 180 })
const instructions = ref('')
const memory = reactive({ enabled: true, background: true, idle_minutes: 30 })
const memoryModel = ref<string | undefined>(undefined)
const maxUpload = ref(100)

function fill(v: api.Settings) {
  s.value = v
  host.value = v.public_host
  Object.assign(smtp, { ...v.smtp, password: '' })
  Object.assign(retention, v.retention)
  imageModel.value = v.default_image_model ? `${v.default_image_model.provider_id}::${v.default_image_model.model_id}` : undefined
  Object.assign(misc, { update_check_hours: v.update_check_hours, audit_retention_days: v.audit_retention_days })
  instructions.value = v.global_instructions ?? ''
  Object.assign(memory, { enabled: v.memory?.enabled ?? true, background: v.memory?.background ?? true, idle_minutes: v.memory?.idle_minutes ?? 30 })
  memoryModel.value = v.memory?.model ? `${v.memory.model.provider_id}::${v.memory.model.model_id}` : undefined
  maxUpload.value = v.max_upload_mb ?? 100
}

async function load() {
  loading.value = true
  try {
    const [v, st, p] = await Promise.all([api.getSettings(), api.storage(), api.providers()])
    fill(v)
    storage.value = st
    providers.value = p
  } catch {
    /* 已统一提示 */
  } finally {
    loading.value = false
  }
}
onMounted(load)

const saving = ref('')
async function save(section: string, body: Record<string, unknown>) {
  saving.value = section
  try {
    fill(await api.putSettings(body))
    toast.success('已保存')
  } catch {
    /* 已统一提示 */
  } finally {
    saving.value = ''
  }
}

function saveSmtp() {
  const out: Record<string, unknown> = { host: smtp.host.trim(), port: Number(smtp.port) || 587, security: smtp.security, username: smtp.username.trim(), from: smtp.from.trim() }
  // 密码留空表示不改（不传字段）
  if (smtp.password) out.password = smtp.password
  save('smtp', { smtp: out })
}

const testTo = ref('')
const testing = ref(false)
async function sendTest() {
  if (!testTo.value.includes('@')) return
  testing.value = true
  try {
    await api.smtpTest(testTo.value.trim())
    toast.success('测试邮件已发送')
  } catch {
    /* 已统一提示 */
  } finally {
    testing.value = false
  }
}

const imageOptions = computed(() =>
  providers.value
    .map((p) => ({
      label: p.name,
      options: p.models.filter((m) => m.enabled && m.kind === 'image').map((m) => ({ value: `${p.id}::${m.model_id}`, label: m.name || m.model_id })),
    }))
    .filter((g) => g.options.length),
)
function saveImage() {
  const k = imageModel.value
  save('image', { default_image_model: k ? { provider_id: k.split('::')[0], model_id: k.slice(k.indexOf('::') + 2) } : null })
}

const chatOptions = computed(() =>
  providers.value
    .map((p) => ({
      label: p.name,
      options: p.models.filter((m) => m.enabled && m.kind === 'chat').map((m) => ({ value: `${p.id}::${m.model_id}`, label: m.name || m.model_id })),
    }))
    .filter((g) => g.options.length),
)
const toRef = (k?: string) => (k ? { provider_id: k.split('::')[0], model_id: k.slice(k.indexOf('::') + 2) } : null)
const instructionsKB = computed(() => new Blob([instructions.value]).size / 1024)
function saveMemory() {
  save('memory', { memory: { ...memory, idle_minutes: Math.floor(memory.idle_minutes || 30), model: toRef(memoryModel.value) } })
}

const totalBytes = computed(() => (storage.value ? storage.value.database_bytes + storage.value.attachments_bytes : 0))
const storageColumns = [
  { title: '用户', dataIndex: 'username', key: 'username' },
  { title: '会话', dataIndex: 'sessions', key: 'sessions', align: 'right' as const, width: 100 },
  { title: '占用', dataIndex: 'bytes', key: 'bytes', align: 'right' as const, width: 120 },
]
</script>

<template>
  <div class="page settings">
    <div class="page-head"><h1>设置</h1></div>
    <a-spin :spinning="loading && !s">
      <template v-if="s">
        <section class="panel">
          <div class="panel-head">基本</div>
          <div class="rows">
            <div class="row">
              <label>对外地址 <InfoTip text="客户端与 worker 连接服务器用的域名或 IP（不带端口和 https://）。会写进客户端地址与 worker 注册码。" /></label>
              <a-input v-model:value="host" class="mono-in" placeholder="limon.example.com" style="width: 320px" />
              <a-button type="primary" :loading="saving === 'host'" :disabled="host.trim() === s.public_host" @click="save('host', { public_host: host.trim() })">保存</a-button>
            </div>
          </div>
        </section>

        <section class="panel">
          <div class="panel-head">邮件（SMTP）<InfoTip text="用于给用户发送定时任务完成、失败、需要确认等通知。" /></div>
          <div class="rows">
            <div class="row">
              <label>服务器</label>
              <a-input v-model:value="smtp.host" placeholder="smtp.example.com" style="width: 260px" />
              <a-input-number v-model:value="smtp.port" :min="1" :max="65535" style="width: 110px" />
            </div>
            <div class="row">
              <label>加密方式</label>
              <a-radio-group v-model:value="smtp.security" option-type="button">
                <a-radio-button value="starttls">STARTTLS</a-radio-button>
                <a-radio-button value="tls">SSL/TLS</a-radio-button>
                <a-radio-button value="none">不加密</a-radio-button>
              </a-radio-group>
            </div>
            <div class="row">
              <label>账号</label>
              <a-input v-model:value="smtp.username" autocomplete="off" style="width: 260px" />
            </div>
            <div class="row">
              <label>密码</label>
              <a-input-password v-model:value="smtp.password" autocomplete="new-password" :placeholder="s.smtp.has_password ? '已设置，留空不改' : '未设置'" style="width: 260px" />
            </div>
            <div class="row">
              <label>发件人</label>
              <a-input v-model:value="smtp.from" placeholder="Limon <limon@example.com>" style="width: 320px" />
            </div>
            <div class="row">
              <label />
              <a-button type="primary" :loading="saving === 'smtp'" @click="saveSmtp">保存</a-button>
            </div>
            <a-divider class="div" />
            <div class="row">
              <label>发送测试邮件</label>
              <a-input v-model:value="testTo" placeholder="收件邮箱" style="width: 260px" @press-enter="sendTest" />
              <a-button :loading="testing" :disabled="!testTo.includes('@')" @click="sendTest"><Send :size="14" /><span>发送</span></a-button>
            </div>
          </div>
        </section>

        <section class="panel">
          <div class="panel-head">数据存储 <InfoTip text="按每个用户分别计算，从最老的会话开始删除；正在运行和置顶的会话不删。每小时检查一次。" /></div>
          <div class="rows">
            <div class="row">
              <label>存储时长</label>
              <a-radio-group v-model:value="retention.mode" class="modes">
                <a-radio value="forever">永久保存</a-radio>
                <a-radio value="days">
                  保留
                  <a-input-number v-model:value="retention.days" :min="1" size="small" style="width: 90px" :disabled="retention.mode !== 'days'" />
                  天
                </a-radio>
                <a-radio value="count">
                  每人最多
                  <a-input-number v-model:value="retention.count" :min="1" size="small" style="width: 90px" :disabled="retention.mode !== 'count'" />
                  个会话
                </a-radio>
                <a-radio value="size">
                  每人最多
                  <a-input-number v-model:value="retention.size_gb" :min="0.01" :step="0.5" size="small" style="width: 90px" :disabled="retention.mode !== 'size'" />
                  GB
                </a-radio>
              </a-radio-group>
            </div>
            <div class="row">
              <label />
              <a-button type="primary" :loading="saving === 'retention'" @click="save('retention', { retention: { ...retention } })">保存</a-button>
            </div>
            <template v-if="storage">
              <a-divider class="div" />
              <div class="row">
                <label>当前占用</label>
                <span class="num">共 {{ bytes(totalBytes) }}</span>
                <span class="secondary">数据库 {{ bytes(storage.database_bytes) }} · 附件 {{ bytes(storage.attachments_bytes) }}</span>
              </div>
              <a-table :columns="storageColumns" :data-source="storage.users" row-key="username" size="small" :pagination="{ pageSize: 10, hideOnSinglePage: true, size: 'small' }" class="stable">
                <template #bodyCell="{ column, record }">
                  <template v-if="column.key === 'bytes'"><span class="num">{{ bytes(record.bytes) }}</span></template>
                </template>
              </a-table>
            </template>
          </div>
        </section>

        <section class="panel">
          <div class="panel-head">全局指令 <InfoTip text="对所有用户、所有会话生效，拼在系统提示里（在智能体提示词与个人指令之前）。" /></div>
          <a-textarea v-model:value="instructions" :auto-size="{ minRows: 6, maxRows: 20 }" placeholder="例如：回答用中文；涉及删除文件前先列出清单并确认" :status="instructionsKB > 20 ? 'error' : undefined" />
          <div class="row-end">
            <span class="muted small" :class="{ over: instructionsKB > 20 }">{{ bytes(Math.round(instructionsKB * 1024)) }} / 20 KB</span>
            <a-button type="primary" :loading="saving === 'instructions'" :disabled="instructionsKB > 20 || instructions.trim() === s.global_instructions" @click="save('instructions', { global_instructions: instructions })">保存</a-button>
          </div>
        </section>

        <section class="panel">
          <div class="panel-head">记忆 <InfoTip text="关闭后所有用户都不再读写记忆。后台整理：会话闲置一段时间后，由模型把值得记住的内容整理进记忆。" /></div>
          <div class="rows">
            <div class="row">
              <label>启用记忆</label>
              <a-switch v-model:checked="memory.enabled" />
            </div>
            <div class="row">
              <label>后台整理</label>
              <a-switch v-model:checked="memory.background" :disabled="!memory.enabled" />
            </div>
            <div class="row">
              <label>闲置多久后整理</label>
              <a-input-number v-model:value="memory.idle_minutes" :min="5" :max="1440" :disabled="!memory.enabled || !memory.background" style="width: 120px" />
              <span class="secondary">分钟</span>
            </div>
            <div class="row">
              <label>整理用的模型 <InfoTip text="留空则用会话当时的模型。" /></label>
              <a-select v-model:value="memoryModel" :options="chatOptions" allow-clear placeholder="会话当时的模型" style="width: 320px" :disabled="!memory.enabled || !memory.background" not-found-content="没有已启用的对话模型" />
            </div>
            <div class="row">
              <label />
              <a-button type="primary" :loading="saving === 'memory'" @click="saveMemory">保存</a-button>
            </div>
          </div>
        </section>

        <section class="panel">
          <div class="panel-head">附件</div>
          <div class="rows">
            <div class="row">
              <label>单个附件上限 <InfoTip text="用户在对话里上传的单个文件最大多少，1 到 1024 MB。" /></label>
              <a-input-number v-model:value="maxUpload" :min="1" :max="1024" style="width: 120px" />
              <span class="secondary">MB</span>
              <a-button type="primary" :loading="saving === 'upload'" :disabled="maxUpload === s.max_upload_mb" @click="save('upload', { max_upload_mb: Math.floor(maxUpload || 100) })">保存</a-button>
            </div>
          </div>
        </section>

        <section class="panel">
          <div class="panel-head">画图</div>
          <div class="rows">
            <div class="row">
              <label>默认画图模型 <InfoTip text="聊天中模型调用画图工具时使用。只能选已启用、类型为「画图」的模型。" /></label>
              <a-select v-model:value="imageModel" :options="imageOptions" allow-clear placeholder="不设置" style="width: 320px" not-found-content="没有已启用的画图模型" />
              <a-button type="primary" :loading="saving === 'image'" @click="saveImage">保存</a-button>
            </div>
          </div>
        </section>

        <section class="panel">
          <div class="panel-head">更新与日志</div>
          <div class="rows">
            <div class="row">
              <label>检查更新间隔 <InfoTip text="0 表示不自动检查。" /></label>
              <a-input-number v-model:value="misc.update_check_hours" :min="0" :max="168" style="width: 120px" />
              <span class="secondary">小时</span>
            </div>
            <div class="row">
              <label>审计日志保留</label>
              <a-input-number v-model:value="misc.audit_retention_days" :min="1" :max="3650" style="width: 120px" />
              <span class="secondary">天</span>
            </div>
            <div class="row">
              <label />
              <a-button type="primary" :loading="saving === 'misc'" @click="save('misc', { update_check_hours: Math.floor(misc.update_check_hours || 0), audit_retention_days: Math.floor(misc.audit_retention_days || 1) })">保存</a-button>
            </div>
          </div>
        </section>
      </template>
    </a-spin>
  </div>
</template>

<style scoped>
.settings .panel {
  max-width: 880px;
}
.mono-in {
  font-family: var(--lm-mono);
}
.modes {
  display: flex;
  flex-direction: column;
  gap: 10px;
}
.div {
  margin: 4px 0;
}
.stable {
  max-width: 560px;
}
.row-end {
  display: flex;
  align-items: center;
  justify-content: flex-end;
  gap: 12px;
  margin-top: 10px;
}
.small {
  font-size: 12px;
}
.over {
  color: var(--lm-danger);
}
</style>
