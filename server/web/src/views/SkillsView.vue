<script setup lang="ts">
import { computed, onMounted, reactive, ref } from 'vue'
import { Download, FileArchive, Paperclip, Plus, RefreshCw, Trash2, Upload } from 'lucide-vue-next'
import * as api from '@/api'
import InfoTip from '@/components/InfoTip.vue'
import { confirm, toast } from '@/utils/feedback'
import { bytes, dateTime } from '@/utils/format'
import { renderMarkdown } from '@/utils/markdown'

const rows = ref<api.Skill[]>([])
const users = ref<api.AdminUser[]>([])
const loading = ref(false)

async function load() {
  loading.value = true
  try {
    ;[rows.value, users.value] = await Promise.all([api.skills(), api.users()])
  } catch {
    /* 已统一提示 */
  } finally {
    loading.value = false
  }
}
onMounted(load)

const userOptions = computed(() => users.value.map((u) => ({ value: u.id, label: u.username })))
const userName = (id: string) => users.value.find((u) => u.id === id)?.username ?? id.slice(0, 8)

const columns = [
  { title: 'Skill', key: 'name' },
  { title: '附件', key: 'files', width: 90 },
  { title: '可用范围', key: 'grants', width: 140 },
  { title: '更新', key: 'updated', width: 150 },
  { title: '', key: 'ops', width: 170, align: 'right' as const, fixed: (window.innerWidth >= 720 ? 'right' : undefined) as 'right' | undefined },
]

// ---------- 导入 zip ----------
const zipInput = ref<HTMLInputElement | null>(null)
const importing = ref(false)
async function onZip(e: Event) {
  const f = (e.target as HTMLInputElement).files?.[0]
  ;(e.target as HTMLInputElement).value = ''
  if (!f) return
  importing.value = true
  try {
    await api.importSkill(f)
    toast.success('已导入')
    load()
  } catch {
    /* 已统一提示 */
  } finally {
    importing.value = false
  }
}

// ---------- 编辑 ----------
const drawer = reactive({ open: false, editing: null as api.Skill | null, busy: false, tab: 'content', view: 'edit' as 'edit' | 'preview' })
const form = reactive<api.SkillInput>({ name: '', title: '', description: '', body: '', all_users: true, users: [] })

function openCreate() {
  drawer.editing = null
  Object.assign(form, { name: '', title: '', description: '', body: '', all_users: true, users: [] })
  Object.assign(drawer, { open: true, tab: 'content', view: 'edit' })
}
function openEdit(s: api.Skill, tab = 'content') {
  drawer.editing = s
  Object.assign(form, { name: s.name, title: s.title, description: s.description, body: s.body, all_users: s.all_users, users: [...s.users] })
  Object.assign(drawer, { open: true, tab, view: 'edit' })
}

const nameOk = computed(() => /^[a-z0-9-]{1,64}$/.test(form.name.trim().toLowerCase()))
const bodyKB = computed(() => new Blob([form.body]).size / 1024)
const canSave = computed(() => nameOk.value && form.description.trim() && bodyKB.value <= 64)
const preview = computed(() => renderMarkdown(form.body))

async function save() {
  if (!canSave.value) return
  const body: api.SkillInput = { ...form, name: form.name.trim().toLowerCase(), users: form.all_users ? [] : form.users }
  drawer.busy = true
  try {
    if (drawer.editing) {
      await api.updateSkill(drawer.editing.id, body)
      toast.success('已保存')
      drawer.open = false
    } else {
      const r = await api.createSkill(body)
      toast.success('已创建，可以继续添加附件')
      drawer.editing = await api.getSkill(r.id)
      drawer.tab = 'files'
    }
    load()
  } catch {
    /* 已统一提示 */
  } finally {
    drawer.busy = false
  }
}

async function remove(s: api.Skill) {
  if (!(await confirm({ title: `删除 Skill「${s.name}」？`, content: '它的附件一起删除；引用它的智能体不再能用它。', danger: true, okText: '删除' }))) return
  try {
    await api.deleteSkill(s.id)
    toast.success('已删除')
    load()
  } catch {
    /* 已统一提示 */
  }
}

// ---------- 附件 ----------
const fileInput = ref<HTMLInputElement | null>(null)
const dir = ref('')
const uploading = ref(false)
async function refreshEditing() {
  if (drawer.editing) drawer.editing = await api.getSkill(drawer.editing.id)
}
async function onFiles(e: Event) {
  const files = Array.from((e.target as HTMLInputElement).files ?? [])
  ;(e.target as HTMLInputElement).value = ''
  if (!drawer.editing || !files.length) return
  const prefix = dir.value.trim().replace(/^\/+|\/+$/g, '')
  uploading.value = true
  try {
    for (const f of files) await api.putSkillFile(drawer.editing.id, prefix ? `${prefix}/${f.name}` : f.name, f)
    toast.success(`已上传 ${files.length} 个文件`)
  } catch {
    /* 已统一提示 */
  } finally {
    uploading.value = false
    await refreshEditing()
    load()
  }
}
async function removeFile(path: string) {
  if (!drawer.editing) return
  if (!(await confirm({ title: `删除附件 ${path}？`, danger: true, okText: '删除' }))) return
  try {
    await api.deleteSkillFile(drawer.editing.id, path)
    await refreshEditing()
    load()
  } catch {
    /* 已统一提示 */
  }
}
const totalSize = computed(() => (drawer.editing?.files ?? []).reduce((s, f) => s + f.size, 0))
</script>

<template>
  <div class="page">
    <div class="page-head">
      <h1>Skills</h1>
      <InfoTip text="系统 Skills 分给所有用户或指定用户，用户可以对自己停用。格式与 Claude Code 的 Skills 相同：SKILL.md（frontmatter 里有 name、description）加附件。" />
      <div class="spacer" />
      <a-button :loading="loading" @click="load"><RefreshCw :size="14" /><span>刷新</span></a-button>
      <a-button :loading="importing" @click="zipInput?.click()"><FileArchive :size="14" /><span>导入 zip</span></a-button>
      <a-button type="primary" @click="openCreate"><Plus :size="15" /><span>新建 Skill</span></a-button>
      <input ref="zipInput" type="file" accept=".zip,application/zip" hidden @change="onZip" />
    </div>

    <div class="panel flush">
      <a-table :columns="columns" :data-source="rows" row-key="id" :loading="loading" :pagination="{ pageSize: 20, hideOnSinglePage: true }" :scroll="{ x: 860 }">
        <template #bodyCell="{ column, record }">
          <template v-if="column.key === 'name'">
            <div class="sname"><code class="mono">{{ record.name }}</code><span v-if="record.title" class="stitle">{{ record.title }}</span></div>
            <div class="muted small ellipsis">{{ record.description }}</div>
          </template>
          <template v-else-if="column.key === 'files'">
            <a v-if="record.files.length" @click="openEdit(record as api.Skill, 'files')">{{ record.files.length }} 个</a>
            <span v-else class="muted">—</span>
          </template>
          <template v-else-if="column.key === 'grants'">
            <span v-if="record.all_users">所有用户</span>
            <a-tooltip v-else :title="record.users.map(userName).join('、') || '无'">
              <span>{{ record.users.length }} 个用户</span>
            </a-tooltip>
          </template>
          <template v-else-if="column.key === 'updated'"><span class="secondary">{{ dateTime(record.updated_at) }}</span></template>
          <template v-else-if="column.key === 'ops'">
            <a-space :size="4">
              <a-button size="small" @click="openEdit(record as api.Skill)">编辑</a-button>
              <a-tooltip title="导出为 zip">
                <a-button size="small" :href="api.skillExportUrl(record.id)" :download="`${record.name}.zip`" aria-label="导出"><Download :size="14" /></a-button>
              </a-tooltip>
              <a-button size="small" danger @click="remove(record as api.Skill)">删除</a-button>
            </a-space>
          </template>
        </template>
      </a-table>
    </div>

    <a-drawer v-model:open="drawer.open" :title="drawer.editing ? `编辑 ${drawer.editing.name}` : '新建 Skill'" :size="760" destroy-on-hidden>
      <a-tabs v-model:active-key="drawer.tab">
        <a-tab-pane key="content" tab="内容">
          <a-form layout="vertical">
            <div class="two">
              <a-form-item required :validate-status="form.name && !nameOk ? 'error' : undefined" :help="form.name && !nameOk ? '只能用小写字母、数字和 -，最长 64 个字符' : undefined">
                <template #label>名字 <InfoTip text="模型用这个名字找到 Skill，例如 pdf-tools。" /></template>
                <a-input v-model:value="form.name" class="mono" :maxlength="64" placeholder="pdf-tools" />
              </a-form-item>
              <a-form-item label="标题">
                <a-input v-model:value="form.title" :maxlength="60" placeholder="显示给用户看的名字" />
              </a-form-item>
            </div>
            <a-form-item required>
              <template #label>描述 <InfoTip text="写清楚这个 Skill 做什么、什么时候用。模型靠描述决定要不要读它。" /></template>
              <a-textarea v-model:value="form.description" :auto-size="{ minRows: 2, maxRows: 5 }" :maxlength="1024" />
            </a-form-item>
            <a-form-item :validate-status="bodyKB > 64 ? 'error' : undefined" :help="bodyKB > 64 ? '正文最长 64 KB' : undefined">
              <template #label>
                <span>正文（Markdown）</span>
                <span class="muted small kb">{{ bytes(Math.round(bodyKB * 1024)) }} / 64 KB</span>
              </template>
              <a-segmented v-model:value="drawer.view" :options="[{ value: 'edit', label: '编辑' }, { value: 'preview', label: '预览' }]" size="small" class="seg" />
              <a-textarea v-if="drawer.view === 'edit'" v-model:value="form.body" class="mono" :auto-size="{ minRows: 14, maxRows: 30 }" />
              <div v-else class="preview md" v-html="preview" />
            </a-form-item>
            <a-form-item label="可用范围">
              <a-radio-group v-model:value="form.all_users" option-type="button">
                <a-radio-button :value="true">所有用户</a-radio-button>
                <a-radio-button :value="false">指定用户</a-radio-button>
              </a-radio-group>
              <a-select v-if="!form.all_users" v-model:value="form.users" mode="multiple" :options="userOptions" placeholder="选择用户" class="below" />
            </a-form-item>
          </a-form>
        </a-tab-pane>
        <a-tab-pane key="files" :disabled="!drawer.editing">
          <template #tab><span class="icon-text"><Paperclip :size="14" />附件<span v-if="drawer.editing?.files.length" class="muted">（{{ drawer.editing.files.length }}）</span></span></template>
          <template v-if="drawer.editing">
            <div class="toolbar">
              <a-input v-model:value="dir" placeholder="保存到子目录（可空），如 scripts" class="mono dir" />
              <a-button type="primary" :loading="uploading" @click="fileInput?.click()"><Upload :size="14" /><span>上传文件</span></a-button>
              <input ref="fileInput" type="file" multiple hidden @change="onFiles" />
              <div class="spacer" />
              <span class="muted small">合计 {{ bytes(totalSize) }} / 20 MB，单个 ≤ 5 MB</span>
            </div>
            <a-empty v-if="!drawer.editing.files.length" description="还没有附件" />
            <div v-else class="files">
              <div v-for="f in drawer.editing.files" :key="f.path" class="file">
                <code class="mono fpath">{{ f.path }}</code>
                <span class="muted small">{{ bytes(f.size) }}</span>
                <a-tooltip title="下载">
                  <a class="fbtn" :href="api.skillFileUrl(drawer.editing.id, f.path)" :download="f.path.split('/').pop()" aria-label="下载"><Download :size="14" /></a>
                </a-tooltip>
                <a-tooltip title="删除">
                  <button type="button" class="fbtn danger" aria-label="删除" @click="removeFile(f.path)"><Trash2 :size="14" /></button>
                </a-tooltip>
              </div>
            </div>
          </template>
        </a-tab-pane>
      </a-tabs>
      <template #footer>
        <div class="foot">
          <a-button @click="drawer.open = false">{{ drawer.tab === 'files' ? '完成' : '取消' }}</a-button>
          <a-button v-if="drawer.tab === 'content'" type="primary" :loading="drawer.busy" :disabled="!canSave" @click="save">{{ drawer.editing ? '保存' : '创建' }}</a-button>
        </div>
      </template>
    </a-drawer>
  </div>
</template>

<style scoped>
.sname {
  display: flex;
  align-items: baseline;
  gap: 8px;
}
.sname code {
  font-weight: 600;
}
.stitle {
  color: var(--lm-text-2);
}
.small {
  font-size: 12px;
}
.ellipsis {
  max-width: 460px;
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
}
.two {
  display: grid;
  grid-template-columns: 1fr 1fr;
  gap: 12px;
}
.mono,
.mono :deep(input),
.mono :deep(textarea) {
  font-family: var(--lm-mono);
  font-size: 12.5px;
}
.kb {
  margin-left: 8px;
  font-weight: 400;
}
.seg {
  margin-bottom: 8px;
}
.preview {
  border: 1px solid var(--lm-border);
  border-radius: 10px;
  padding: 12px 16px;
  min-height: 300px;
  max-height: 640px;
  overflow: auto;
}
.below {
  width: 100%;
  margin-top: 10px;
}
.dir {
  width: 260px;
}
.files {
  border: 1px solid var(--lm-border);
  border-radius: 10px;
}
.file {
  display: flex;
  align-items: center;
  gap: 10px;
  padding: 8px 12px;
  border-bottom: 1px solid var(--lm-border);
}
.file:last-child {
  border-bottom: 0;
}
.fpath {
  flex: 1;
  min-width: 0;
  word-break: break-all;
}
.fbtn {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  width: 26px;
  height: 26px;
  border: 0;
  border-radius: 6px;
  background: transparent;
  color: var(--lm-text-2);
  cursor: pointer;
}
.fbtn:hover {
  background: var(--lm-hover);
  color: var(--lm-text);
}
.fbtn.danger:hover {
  color: var(--lm-danger);
}
.foot {
  display: flex;
  justify-content: flex-end;
  gap: 8px;
}
.md {
  font-size: 14px;
  line-height: 1.65;
}
.md :deep(pre) {
  background: var(--lm-code-bg);
  border-radius: 8px;
  padding: 10px 12px;
  overflow: auto;
}
.md :deep(code) {
  font-family: var(--lm-mono);
  font-size: 12.5px;
}
.md :deep(table) {
  border-collapse: collapse;
  margin: 6px 0;
}
.md :deep(th),
.md :deep(td) {
  border: 1px solid var(--lm-border);
  padding: 4px 10px;
}
.md :deep(:not(pre) > code) {
  background: var(--lm-code-bg);
  border-radius: 4px;
  padding: 1px 5px;
}
</style>
