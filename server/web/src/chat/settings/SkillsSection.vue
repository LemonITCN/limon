<script setup lang="ts">
import { computed, onMounted, reactive, ref } from 'vue'
import { Download, FileArchive, Paperclip, Plus, Trash2, Upload } from 'lucide-vue-next'
import InfoTip from '@/components/InfoTip.vue'
import * as api from '../api'
import { chat, reloadSkills } from '../store'
import { bytes } from '../util'
import { ui } from '../ui'
import { confirm, toast } from '@/utils/feedback'
import { renderMarkdown } from '@/utils/markdown'

// Skills（docs/ui.md 6.3）：系统的只能启用 / 停用；我的可新建、编辑、附件、导入导出
onMounted(reloadSkills)
const system = computed(() => chat.skills.filter((s) => !s.editable))
const mine = computed(() => chat.skills.filter((s) => s.editable))

async function setEnabled(s: api.Skill, v: boolean) {
  s.enabled = v
  try {
    await api.setSkillEnabled(s.id, v)
  } catch {
    s.enabled = !v
  }
}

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
    reloadSkills()
  } catch {
    /* 已统一提示 */
  } finally {
    importing.value = false
  }
}

// ---------- 编辑 / 查看 ----------
const ed = reactive({ open: false, editing: null as api.Skill | null, readonly: false, busy: false, tab: 'content', view: 'edit' as 'edit' | 'preview' })
const form = reactive<api.SkillInput>({ name: '', title: '', description: '', body: '' })

function openCreate() {
  ed.editing = null
  Object.assign(form, { name: '', title: '', description: '', body: '' })
  Object.assign(ed, { open: true, readonly: false, tab: 'content', view: 'edit' })
}
async function openEdit(s: api.Skill) {
  ed.editing = s
  Object.assign(form, { name: s.name, title: s.title, description: s.description, body: s.body })
  Object.assign(ed, { open: true, readonly: !s.editable, tab: 'content', view: s.editable ? 'edit' : 'preview' })
  try {
    const full = await api.getSkill(s.id)
    ed.editing = full
    form.body = full.body
  } catch {
    /* 已统一提示 */
  }
}

const nameOk = computed(() => /^[a-z0-9-]{1,64}$/.test(form.name.trim().toLowerCase()))
const bodyKB = computed(() => new Blob([form.body]).size / 1024)
const canSave = computed(() => nameOk.value && !!form.description.trim() && bodyKB.value <= 64)
const preview = computed(() => renderMarkdown(form.body))

async function save() {
  if (!canSave.value) return
  const body: api.SkillInput = { ...form, name: form.name.trim().toLowerCase() }
  ed.busy = true
  try {
    if (ed.editing) {
      await api.updateSkill(ed.editing.id, body)
      toast.success('已保存')
      ed.open = false
    } else {
      const r = await api.createSkill(body)
      toast.success('已创建，可以继续添加附件')
      ed.editing = await api.getSkill(r.id)
      ed.tab = 'files'
    }
    reloadSkills()
  } catch {
    /* 已统一提示 */
  } finally {
    ed.busy = false
  }
}

async function remove() {
  const s = ed.editing
  if (!s) return
  if (!(await confirm({ title: `删除 Skill「${s.name}」？`, content: '它的附件一起删除。', danger: true, okText: '删除' }))) return
  try {
    await api.deleteSkill(s.id)
    toast.success('已删除')
    ed.open = false
    reloadSkills()
  } catch {
    /* 已统一提示 */
  }
}

// ---------- 附件 ----------
const fileInput = ref<HTMLInputElement | null>(null)
const dir = ref('')
const uploading = ref(false)
async function refreshEditing() {
  if (ed.editing) ed.editing = await api.getSkill(ed.editing.id)
}
async function onFiles(e: Event) {
  const files = Array.from((e.target as HTMLInputElement).files ?? [])
  ;(e.target as HTMLInputElement).value = ''
  if (!ed.editing || !files.length) return
  const prefix = dir.value.trim().replace(/^\/+|\/+$/g, '')
  uploading.value = true
  try {
    for (const f of files) await api.putSkillFile(ed.editing.id, prefix ? `${prefix}/${f.name}` : f.name, f)
    toast.success(`已上传 ${files.length} 个文件`)
  } catch {
    /* 已统一提示 */
  } finally {
    uploading.value = false
    await refreshEditing()
    reloadSkills()
  }
}
async function removeFile(path: string) {
  if (!ed.editing) return
  if (!(await confirm({ title: `删除附件 ${path}？`, danger: true, okText: '删除' }))) return
  try {
    await api.deleteSkillFile(ed.editing.id, path)
    await refreshEditing()
    reloadSkills()
  } catch {
    /* 已统一提示 */
  }
}
const totalSize = computed(() => (ed.editing?.files ?? []).reduce((s, f) => s + f.size, 0))
</script>

<template>
  <div>
    <h2 class="ch-h2">
      Skills
      <InfoTip text="Skill 是一份「什么时候用、怎么做」的说明书，可以带附件，格式与 Claude Code 的 Skills 相同。模型按描述判断要不要用；在消息开头写 /名字 可以直接调用。" />
      <span class="sp" />
      <a-button :loading="importing" @click="zipInput?.click()"><FileArchive :size="14" /><span>导入 zip</span></a-button>
      <a-button type="primary" @click="openCreate"><Plus :size="15" /><span>新建</span></a-button>
      <input ref="zipInput" type="file" accept=".zip,application/zip" hidden @change="onZip" />
    </h2>

    <template v-for="grp in [{ t: '系统', l: system }, { t: '我的', l: mine }]" :key="grp.t">
      <div class="ch-card-title">{{ grp.t }}</div>
      <div class="ch-card">
        <div v-if="!grp.l.length" class="ch-row"><span class="secondary">{{ grp.t === '我的' ? '还没有自己的 Skill' : '没有系统 Skill' }}</span></div>
        <div v-for="k in grp.l" :key="k.id" class="ch-row click" @click="openEdit(k)">
          <div class="lbl">
            <code class="nm">/{{ k.name }}</code><span v-if="k.title" class="tt">{{ k.title }}</span>
            <div class="sub ell">{{ k.description }}</div>
          </div>
          <span v-if="k.files.length" class="files-n"><Paperclip :size="12" />{{ k.files.length }}</span>
          <a-tooltip title="导出为 zip">
            <a class="fbtn" :href="api.skillExportUrl(k.id)" :download="`${k.name}.zip`" aria-label="导出" @click.stop><Download :size="15" /></a>
          </a-tooltip>
          <a-switch size="small" :checked="k.enabled" @click.stop @change="(v: unknown) => setEnabled(k, !!v)" />
        </div>
      </div>
    </template>

    <a-drawer v-model:open="ed.open" :title="ed.readonly ? ed.editing?.name : ed.editing ? `编辑 ${ed.editing.name}` : '新建 Skill'" :size="ui.compact ? '100%' : 720" destroy-on-hidden>
      <a-tabs v-model:active-key="ed.tab">
        <a-tab-pane key="content" tab="内容">
          <a-form layout="vertical" :disabled="ed.readonly">
            <div class="two">
              <a-form-item required :validate-status="form.name && !nameOk ? 'error' : undefined" :help="form.name && !nameOk ? '只能用小写字母、数字和 -，最长 64 个字符' : undefined">
                <template #label>名字 <InfoTip text="也是 /名字 的调用名，例如 pdf-tools。" /></template>
                <a-input v-model:value="form.name" class="mono" :maxlength="64" placeholder="pdf-tools" />
              </a-form-item>
              <a-form-item label="显示名"><a-input v-model:value="form.title" :maxlength="60" /></a-form-item>
            </div>
            <a-form-item required>
              <template #label>描述 <InfoTip text="写清楚做什么、什么时候用。模型靠描述决定要不要读它。" /></template>
              <a-textarea v-model:value="form.description" :auto-size="{ minRows: 2, maxRows: 5 }" :maxlength="1024" />
            </a-form-item>
            <a-form-item :validate-status="bodyKB > 64 ? 'error' : undefined" :help="bodyKB > 64 ? '正文最长 64 KB' : undefined">
              <template #label>
                <span>正文（Markdown）</span>
                <span class="kb">{{ bytes(Math.round(bodyKB * 1024)) }} / 64 KB</span>
              </template>
              <a-segmented v-if="!ed.readonly" v-model:value="ed.view" :options="[{ value: 'edit', label: '编辑' }, { value: 'preview', label: '预览' }]" size="small" class="seg" />
              <a-textarea v-if="ed.view === 'edit'" v-model:value="form.body" class="mono" :auto-size="{ minRows: 12, maxRows: 30 }" />
              <div v-else class="preview md" v-html="preview" />
            </a-form-item>
          </a-form>
        </a-tab-pane>
        <a-tab-pane key="files" :disabled="!ed.editing">
          <template #tab><span class="icon-text"><Paperclip :size="14" />附件<span v-if="ed.editing?.files.length" class="secondary">（{{ ed.editing.files.length }}）</span></span></template>
          <template v-if="ed.editing">
            <div v-if="!ed.readonly" class="toolbar">
              <a-input v-model:value="dir" placeholder="保存到子目录（可空）" class="mono dir" />
              <a-button type="primary" :loading="uploading" @click="fileInput?.click()"><Upload :size="14" /><span>上传文件</span></a-button>
              <input ref="fileInput" type="file" multiple hidden @change="onFiles" />
              <span class="secondary small">合计 {{ bytes(totalSize) }} / 20 MB，单个 ≤ 5 MB</span>
            </div>
            <a-empty v-if="!ed.editing.files.length" description="没有附件" />
            <div v-else class="files">
              <div v-for="f in ed.editing.files" :key="f.path" class="file">
                <code class="mono fpath">{{ f.path }}</code>
                <span class="secondary small">{{ bytes(f.size) }}</span>
                <a class="fbtn" :href="api.skillFileUrl(ed.editing.id, f.path)" :download="f.path.split('/').pop()" aria-label="下载" title="下载"><Download :size="14" /></a>
                <button v-if="!ed.readonly" type="button" class="fbtn danger" aria-label="删除" title="删除" @click="removeFile(f.path)"><Trash2 :size="14" /></button>
              </div>
            </div>
          </template>
        </a-tab-pane>
      </a-tabs>
      <template #footer>
        <div class="foot">
          <a-button v-if="ed.editing && !ed.readonly" danger @click="remove">删除</a-button>
          <span class="sp" />
          <a-button @click="ed.open = false">{{ ed.readonly || ed.tab === 'files' ? '关闭' : '取消' }}</a-button>
          <a-button v-if="!ed.readonly && ed.tab === 'content'" type="primary" :loading="ed.busy" :disabled="!canSave" @click="save">{{ ed.editing ? '保存' : '创建' }}</a-button>
        </div>
      </template>
    </a-drawer>
  </div>
</template>

<style scoped>
.sp {
  flex: 1;
}
.click {
  cursor: pointer;
}
.click:hover {
  background: var(--ch-hover);
}
.nm {
  font-family: var(--lm-mono);
  font-size: 13px;
  font-weight: 600;
}
.tt {
  margin-left: 8px;
  color: var(--lm-text-2);
}
.ell {
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
}
.files-n {
  display: inline-flex;
  align-items: center;
  gap: 3px;
  font-size: 12px;
  color: var(--lm-text-3);
}
.small {
  font-size: 12px;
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
  font-size: 12px;
  color: var(--lm-text-3);
}
.seg {
  margin-bottom: 8px;
}
.preview {
  border: 1px solid var(--lm-border);
  border-radius: 10px;
  padding: 12px 16px;
  min-height: 240px;
  max-height: 640px;
  overflow: auto;
}
.toolbar {
  display: flex;
  align-items: center;
  flex-wrap: wrap;
  gap: 10px;
  margin-bottom: 14px;
}
.dir {
  width: 220px;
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
  width: 28px;
  height: 28px;
  border: 0;
  border-radius: 6px;
  background: transparent;
  color: var(--lm-text-2);
  cursor: pointer;
}
.fbtn:hover {
  background: var(--ch-hover);
  color: var(--lm-text);
}
.fbtn.danger:hover {
  color: var(--lm-danger);
}
.foot {
  display: flex;
  align-items: center;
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
.md :deep(:not(pre) > code) {
  background: var(--lm-code-bg);
  border-radius: 4px;
  padding: 1px 5px;
}
@media (max-width: 600px) {
  .two {
    grid-template-columns: 1fr;
    gap: 0;
  }
}
</style>
