<script setup lang="ts">
import { computed, h, onMounted, reactive, ref } from 'vue'
import { Ban, Ellipsis, KeyRound, LogOut, Plus, RefreshCw, ShieldOff, Trash2, UserCheck } from 'lucide-vue-next'
import * as api from '@/api'
import InfoTip from '@/components/InfoTip.vue'
import { confirm, toast } from '@/utils/feedback'
import { ago } from '@/utils/format'
import { session } from '@/stores/session'

const rows = ref<api.AdminUser[]>([])
const workers = ref<api.Worker[]>([])
const providers = ref<api.Provider[]>([])
const loading = ref(false)

async function load() {
  loading.value = true
  try {
    const [u, w, p] = await Promise.all([api.users(), api.workers(), api.providers()])
    rows.value = u
    workers.value = w
    providers.value = p
  } catch {
    /* 已统一提示 */
  } finally {
    loading.value = false
  }
}
onMounted(load)

const workerOptions = computed(() => workers.value.map((w) => ({ value: w.id, label: w.name })))
const modelKey = (m: api.ModelRef) => `${m.provider_id}::${m.model_id}`
const modelOptions = computed(() =>
  providers.value
    .map((p) => ({
      label: p.name,
      options: p.models.filter((m) => m.enabled).map((m) => ({ value: modelKey({ provider_id: p.id, model_id: m.model_id }), label: m.name || m.model_id })),
    }))
    .filter((g) => g.options.length),
)

const columns = [
  { title: '用户', key: 'user', width: 220 },
  { title: '角色', key: 'role', width: 90 },
  { title: '状态', key: 'status', width: 150 },
  { title: 'Worker', key: 'workers', width: 180 },
  { title: '模型', key: 'models', width: 110 },
  { title: '最近登录', key: 'last', width: 120 },
  { title: '', key: 'ops', width: 130, align: 'right' as const, fixed: (window.innerWidth >= 720 ? 'right' : undefined) as 'right' | undefined },
]

function workerNames(ids: string[]) {
  return ids.map((id) => workers.value.find((w) => w.id === id)?.name ?? id.slice(0, 8))
}

// ---------- 新建 / 编辑 ----------
const drawer = reactive({ open: false, editing: null as api.AdminUser | null, busy: false })
const form = reactive({
  username: '',
  password: '',
  display_name: '',
  email: '',
  role: 'user' as api.Role,
  disabled: false,
  workers: [] as string[],
  modelsAll: true,
  models: [] as string[],
})

function openCreate() {
  drawer.editing = null
  Object.assign(form, { username: '', password: '', display_name: '', email: '', role: 'user', disabled: false, workers: [], modelsAll: true, models: [] })
  drawer.open = true
}

function openEdit(u: api.AdminUser) {
  drawer.editing = u
  Object.assign(form, {
    username: u.username,
    password: '',
    display_name: u.display_name,
    email: u.email,
    role: u.role,
    disabled: u.disabled,
    workers: [...u.workers],
    modelsAll: u.models.all,
    models: u.models.list.map(modelKey),
  })
  drawer.open = true
}

function input(u?: api.AdminUser, patch: Partial<api.UserInput> = {}): api.UserInput {
  if (u) {
    return { display_name: u.display_name, email: u.email, role: u.role, disabled: u.disabled, workers: u.workers, models: u.models, ...patch }
  }
  return {
    display_name: form.display_name.trim(),
    email: form.email.trim(),
    role: form.role,
    disabled: form.disabled,
    workers: form.workers,
    models: {
      all: form.modelsAll,
      list: form.modelsAll ? [] : form.models.map((k) => ({ provider_id: k.split('::')[0], model_id: k.slice(k.indexOf('::') + 2) })),
    },
  }
}

async function save() {
  drawer.busy = true
  try {
    if (drawer.editing) {
      await api.updateUser(drawer.editing.id, input())
      toast.success('已保存')
    } else {
      await api.createUser({ ...input(), username: form.username.trim(), password: form.password })
      toast.success('已创建，用户首次登录需要修改密码')
    }
    drawer.open = false
    load()
  } catch {
    /* 已统一提示 */
  } finally {
    drawer.busy = false
  }
}

// ---------- 其他操作 ----------
const isSelf = (u: api.AdminUser) => u.id === session.user?.id

function moreItems(u: api.AdminUser) {
  const i = (c: any) => () => h(c, { size: 14 })
  return [
    { key: 'pw', icon: i(KeyRound), label: '重置密码' },
    { key: '2fa', icon: i(ShieldOff), label: '重置两步验证', disabled: !u.totp_enabled },
    { key: 'tokens', icon: i(LogOut), label: '注销全部登录' },
    { key: 'toggle', icon: i(u.disabled ? UserCheck : Ban), label: u.disabled ? '启用' : '停用', disabled: isSelf(u) },
    { type: 'divider' as const },
    { key: 'delete', icon: i(Trash2), label: '删除', danger: true, disabled: isSelf(u) },
  ]
}

const pwModal = reactive({ open: false, user: null as api.AdminUser | null, password: '', busy: false })

async function onMore(u: api.AdminUser, key: string) {
  try {
    if (key === 'pw') {
      Object.assign(pwModal, { open: true, user: u, password: '', busy: false })
    } else if (key === '2fa') {
      if (!(await confirm({ title: `重置 ${u.username} 的两步验证？`, content: '会关闭两步验证、删除生物识别密钥并注销全部登录，用户需要重新绑定。', danger: true, okText: '重置' }))) return
      await api.reset2fa(u.id)
      toast.success('已重置两步验证')
      load()
    } else if (key === 'tokens') {
      if (!(await confirm({ title: `注销 ${u.username} 的全部登录？`, content: '这个用户在所有设备上都需要重新登录。', okText: '注销' }))) return
      await api.revokeTokens(u.id)
      toast.success('已注销全部登录')
    } else if (key === 'toggle') {
      if (!u.disabled && !(await confirm({ title: `停用 ${u.username}？`, content: '停用后无法登录，现有登录会被注销。', danger: true, okText: '停用' }))) return
      await api.updateUser(u.id, input(u, { disabled: !u.disabled }))
      toast.success(u.disabled ? '已启用' : '已停用')
      load()
    } else if (key === 'delete') {
      if (!(await confirm({ title: `删除用户 ${u.username}？`, content: '会同时删除这个用户的全部会话、消息与附件，无法恢复。', danger: true, okText: '删除' }))) return
      await api.deleteUser(u.id)
      toast.success('已删除')
      load()
    }
  } catch {
    /* 已统一提示 */
  }
}

async function resetPassword() {
  if (!pwModal.user || pwModal.password.length < 10) return
  pwModal.busy = true
  try {
    await api.resetPassword(pwModal.user.id, pwModal.password)
    toast.success('已重置，用户下次登录需要修改密码')
    pwModal.open = false
  } catch {
    /* 已统一提示 */
  } finally {
    pwModal.busy = false
  }
}

function randomPassword() {
  const chars = 'ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnpqrstuvwxyz23456789'
  const a = new Uint32Array(14)
  crypto.getRandomValues(a)
  return Array.from(a, (x) => chars[x % chars.length]).join('')
}

const canSave = computed(() => {
  if (drawer.editing) return true
  return /^[A-Za-z0-9._-]{3,32}$/.test(form.username.trim()) && form.password.length >= 10
})
</script>

<template>
  <div class="page">
    <div class="page-head">
      <h1>用户</h1>
      <div class="spacer" />
      <a-button :loading="loading" @click="load"><RefreshCw :size="14" /><span>刷新</span></a-button>
      <a-button type="primary" @click="openCreate"><Plus :size="15" /><span>新建用户</span></a-button>
    </div>

    <div class="panel flush">
      <a-table :columns="columns" :data-source="rows" row-key="id" :loading="loading" :pagination="{ pageSize: 20, hideOnSinglePage: true }" :scroll="{ x: 900 }">
        <template #bodyCell="{ column, record }">
          <template v-if="column.key === 'user'">
            <div class="who">
              <span class="uname">{{ record.username }}</span>
              <span v-if="record.display_name && record.display_name !== record.username" class="muted">{{ record.display_name }}</span>
            </div>
            <div v-if="record.email" class="muted small">{{ record.email }}</div>
          </template>
          <template v-else-if="column.key === 'role'">
            <a-tag :color="record.role === 'admin' ? 'gold' : undefined" :bordered="false">{{ record.role === 'admin' ? '管理员' : '用户' }}</a-tag>
          </template>
          <template v-else-if="column.key === 'status'">
            <span v-if="record.disabled" class="status bad">已停用</span>
            <span v-else-if="record.must_change_password" class="status warn">待改密码</span>
            <span v-else class="status ok">正常</span>
            <div class="muted small">两步验证{{ record.totp_enabled ? '已开' : '未开' }}</div>
          </template>
          <template v-else-if="column.key === 'workers'">
            <span v-if="!record.workers.length" class="muted">—</span>
            <a-tag v-for="n in workerNames(record.workers)" :key="n" :bordered="false">{{ n }}</a-tag>
          </template>
          <template v-else-if="column.key === 'models'">
            <span v-if="record.models.all">全部</span>
            <span v-else>{{ record.models.list.length }} 个</span>
          </template>
          <template v-else-if="column.key === 'last'">
            <span class="secondary">{{ ago(record.last_login_at) }}</span>
          </template>
          <template v-else-if="column.key === 'ops'">
            <a-space :size="4">
              <a-button size="small" @click="openEdit(record)">编辑</a-button>
              <a-dropdown :trigger="['click']" :menu="{ items: moreItems(record) }" @menu-click="(e: any) => onMore(record, String(e.key))">
                <a-button size="small" aria-label="更多"><Ellipsis :size="14" /></a-button>
              </a-dropdown>
            </a-space>
          </template>
        </template>
      </a-table>
    </div>

    <a-drawer v-model:open="drawer.open" :title="drawer.editing ? `编辑用户 ${drawer.editing.username}` : '新建用户'" :size="480" destroy-on-hidden>
      <a-form layout="vertical">
        <template v-if="!drawer.editing">
          <a-form-item label="用户名" required>
            <a-input v-model:value="form.username" :maxlength="32" placeholder="3 到 32 位字母、数字或 ._-" autocomplete="off" />
          </a-form-item>
          <a-form-item required>
            <template #label>初始密码 <InfoTip text="至少 10 位。用户首次登录时必须修改。" /></template>
            <a-space-compact style="width: 100%">
              <a-input v-model:value="form.password" autocomplete="new-password" class="mono-input" />
              <a-button @click="form.password = randomPassword()">随机生成</a-button>
            </a-space-compact>
          </a-form-item>
        </template>
        <a-form-item label="显示名">
          <a-input v-model:value="form.display_name" :maxlength="40" />
        </a-form-item>
        <a-form-item label="邮箱">
          <a-input v-model:value="form.email" placeholder="用于接收任务通知" />
        </a-form-item>
        <a-form-item label="角色">
          <a-radio-group v-model:value="form.role" option-type="button" :disabled="!!drawer.editing && drawer.editing.id === session.user?.id">
            <a-radio-button value="user">用户</a-radio-button>
            <a-radio-button value="admin">管理员</a-radio-button>
          </a-radio-group>
        </a-form-item>
        <a-form-item v-if="drawer.editing && drawer.editing.id !== session.user?.id" label="停用">
          <a-switch v-model:checked="form.disabled" />
        </a-form-item>
        <a-form-item>
          <template #label>可用 Worker <InfoTip text="用户只能在会话里引用分配给他的 worker。也可以在 Worker 页面按电脑分配。" /></template>
          <a-select v-model:value="form.workers" mode="multiple" :options="workerOptions" placeholder="不分配" allow-clear />
        </a-form-item>
        <a-form-item label="可用模型">
          <a-radio-group v-model:value="form.modelsAll" option-type="button">
            <a-radio-button :value="true">全部</a-radio-button>
            <a-radio-button :value="false">指定模型</a-radio-button>
          </a-radio-group>
          <a-select
            v-if="!form.modelsAll"
            v-model:value="form.models"
            mode="multiple"
            :options="modelOptions"
            placeholder="选择已启用的模型"
            style="width: 100%; margin-top: 10px"
            :not-found-content="'没有已启用的模型'"
          />
        </a-form-item>
      </a-form>
      <template #footer>
        <div class="drawer-foot">
          <a-button @click="drawer.open = false">取消</a-button>
          <a-button type="primary" :loading="drawer.busy" :disabled="!canSave" @click="save">{{ drawer.editing ? '保存' : '创建' }}</a-button>
        </div>
      </template>
    </a-drawer>

    <a-modal v-model:open="pwModal.open" :title="`重置 ${pwModal.user?.username} 的密码`" ok-text="重置" cancel-text="取消" :confirm-loading="pwModal.busy" :ok-button-props="{ disabled: pwModal.password.length < 10 }" @ok="resetPassword">
      <p class="secondary">重置后会注销这个用户的全部登录，下次登录必须修改密码。</p>
      <a-space-compact style="width: 100%">
        <a-input v-model:value="pwModal.password" placeholder="新密码，至少 10 位" autocomplete="new-password" />
        <a-button @click="pwModal.password = randomPassword()">随机生成</a-button>
      </a-space-compact>
    </a-modal>
  </div>
</template>

<style scoped>
.who {
  display: flex;
  gap: 8px;
  align-items: baseline;
}
.uname {
  font-weight: 550;
}
.small {
  font-size: 12px;
}
.drawer-foot {
  display: flex;
  justify-content: flex-end;
  gap: 8px;
}
</style>
