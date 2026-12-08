<script setup lang="ts">
import { computed, onMounted, reactive, ref } from 'vue'
import { ArrowDown, ArrowUp, KeyRound, Play, Plus, RefreshCw, ShieldCheck, Trash2 } from 'lucide-vue-next'
import * as api from '@/api'
import InfoTip from '@/components/InfoTip.vue'
import { confirm, toast } from '@/utils/feedback'
import { ago } from '@/utils/format'

const list = ref<api.SearchProvider[]>([])
const kinds = ref<{ kind: string; label: string }[]>([])
const loading = ref(false)

const KIND_TIPS: Record<string, string> = {
  volc_custom: '火山引擎控制台「联网搜索 → API Key 管理」创建。国内内容效果好、时延低，支持时间范围与站点限定，订阅套餐 Key 与按量 Key 都能用。',
  volc_global: '覆盖全球站点，适合搜海外、英文内容。只能用「按量后付费」的 Key；不支持时间范围与站点限定（会被忽略）。',
  bocha: '博查开放平台（open.bochaai.com）创建 API Key。国内内容，支持时间范围与站点限定，按次计费。',
  searxng: '自己部署的 SearXNG 聚合搜索，免费。settings.yml 的 search.formats 要加上 json。支持时间范围；站点限定只支持一个站点，排除站点会被忽略。',
}
const KEY_TIP_SEARXNG = 'SearXNG 本身没有 Key。前面加了反向代理校验 Key 时填这里，请求会带上 Authorization: Bearer <Key>；没有就留空。Key 只保存在服务器，加密存储。'

async function load() {
  loading.value = true
  try {
    const r = await api.searchProviders()
    list.value = r.providers
    kinds.value = r.kinds
  } catch {
    /* 已统一提示 */
  } finally {
    loading.value = false
  }
}
onMounted(load)

const enabledCount = computed(() => list.value.filter((p) => p.enabled).length)
const kindOptions = computed(() => kinds.value.map((k) => ({ value: k.kind, label: k.label })))
const labelOf = (k: string) => kinds.value.find((x) => x.kind === k)?.label ?? k

// ---------- 添加 ----------
const add = reactive({ open: false, kind: 'volc_custom', name: '', key: '', url: '', busy: false })
const addReady = computed(() => (add.kind === 'searxng' ? !!add.url.trim() : !!add.key.trim()))
function openAdd() {
  Object.assign(add, { open: true, kind: 'volc_custom', name: labelOf('volc_custom'), key: '', url: '', busy: false })
}
function onKind() {
  if (!add.name || kinds.value.some((k) => k.label === add.name)) add.name = labelOf(add.kind)
}
async function submitAdd() {
  if (!addReady.value) return
  add.busy = true
  try {
    const r = await api.addSearchProvider({ kind: add.kind, name: add.name.trim(), api_key: add.key.trim(), base_url: add.kind === 'searxng' ? add.url.trim() : undefined })
    add.open = false
    add.key = ''
    await load()
    const p = list.value.find((x) => x.id === r.id)
    if (p) test(p)
  } catch {
    /* 已统一提示 */
  } finally {
    add.busy = false
  }
}

// ---------- 改名 / 换 Key ----------
const edit = reactive({ open: false, p: null as api.SearchProvider | null, name: '', key: '', url: '', busy: false })
function openEdit(p: api.SearchProvider) {
  Object.assign(edit, { open: true, p, name: p.name, key: '', url: p.base_url, busy: false })
}
async function submitEdit() {
  if (!edit.p || !edit.name.trim()) return
  edit.busy = true
  try {
    await api.updateSearchProvider(edit.p.id, { name: edit.name.trim(), api_key: edit.key.trim(), base_url: edit.p.kind === 'searxng' ? edit.url.trim() : undefined })
    toast.success('已保存')
    edit.open = false
    edit.key = ''
    load()
  } catch {
    /* 已统一提示 */
  } finally {
    edit.busy = false
  }
}

async function setEnabled(p: api.SearchProvider, v: boolean) {
  try {
    await api.updateSearchProvider(p.id, { enabled: v })
    p.enabled = v
  } catch {
    load()
  }
}

async function remove(p: api.SearchProvider) {
  if (!(await confirm({ title: `删除「${p.name}」？`, content: enabledCount.value <= 1 && p.enabled ? '这是最后一个启用的搜索服务，删除后所有会话都不能联网搜索（打开网页不受影响）。' : undefined, danger: true, okText: '删除' }))) return
  try {
    await api.deleteSearchProvider(p.id)
    toast.success('已删除')
    load()
  } catch {
    /* 已统一提示 */
  }
}

async function move(i: number, d: -1 | 1) {
  const arr = [...list.value]
  const j = i + d
  if (j < 0 || j >= arr.length) return
  ;[arr[i], arr[j]] = [arr[j], arr[i]]
  list.value = arr
  try {
    await api.orderSearchProviders(arr.map((p) => p.id))
  } catch {
    load()
  }
}

// ---------- 测试 ----------
const tester = reactive({ open: false, p: null as api.SearchProvider | null, query: '今天的新闻', busy: false, result: null as api.SearchTest | null })
function test(p: api.SearchProvider) {
  Object.assign(tester, { open: true, p, busy: false, result: null })
  runTest()
}
async function runTest() {
  if (!tester.p) return
  tester.busy = true
  tester.result = null
  try {
    tester.result = await api.testSearchProvider(tester.p.id, tester.query.trim())
  } catch {
    /* 已统一提示 */
  } finally {
    tester.busy = false
    load()
  }
}
</script>

<template>
  <div class="page">
    <div class="page-head">
      <h1>联网搜索</h1>
      <span class="keynote"><ShieldCheck :size="14" /> Key 只保存在服务器，加密存储</span>
      <div class="spacer" />
      <a-button :loading="loading" @click="load"><RefreshCw :size="14" /><span>刷新</span></a-button>
      <a-button type="primary" @click="openAdd"><Plus :size="15" /><span>添加搜索服务</span></a-button>
    </div>

    <p class="lead">
      按顺序主备：排在最前面的启用服务先用，欠费、限流、超时或报错时自动换下一个。用户在会话设置里可以关闭联网搜索（新会话默认打开）。
      <InfoTip text="打开网页（web_fetch）由服务器自己抓取，不经过这里的服务商，也不受会话里联网搜索开关的影响；为防止资料外泄，模型只能打开对话里出现过的网址。" />
    </p>

    <a-spin :spinning="loading && !list.length">
      <a-empty v-if="!loading && !list.length" description="还没有添加搜索服务，模型暂时不能联网搜索" class="empty" />
      <section v-for="(p, i) in list" :key="p.id" class="panel row">
        <div class="order">
          <a-button size="small" type="text" aria-label="上移" :disabled="i === 0" @click="move(i, -1)"><ArrowUp :size="14" /></a-button>
          <span class="rank">{{ i + 1 }}</span>
          <a-button size="small" type="text" aria-label="下移" :disabled="i === list.length - 1" @click="move(i, 1)"><ArrowDown :size="14" /></a-button>
        </div>
        <div class="body">
          <div class="panel-head">
            <a-switch size="small" :checked="p.enabled" @change="(v: any) => setEnabled(p, !!v)" />
            <span :class="{ off: !p.enabled }">{{ p.name }}</span>
            <a-tag :bordered="false">{{ p.kind_label }}</a-tag>
            <div class="spacer" />
            <a-button size="small" @click="test(p)"><Play :size="14" /><span>测试</span></a-button>
            <a-button size="small" @click="openEdit(p)"><KeyRound :size="14" /><span>{{ p.kind === 'searxng' ? '编辑' : '改名 / 换 Key' }}</span></a-button>
            <a-button size="small" danger aria-label="删除" @click="remove(p)"><Trash2 :size="14" /></a-button>
          </div>
          <div class="meta">
            <span v-if="p.base_url">地址 <code class="mono">{{ p.base_url }}</code></span>
            <span v-if="p.key_hint">Key <code class="mono">{{ p.key_hint }}</code></span>
            <span v-else-if="p.kind === 'searxng'">不带 Key</span>
            <span v-if="p.last_ok_at">最近成功 {{ ago(p.last_ok_at) }}</span>
            <span v-else>还没有成功搜索过</span>
          </div>
          <a-alert v-if="p.last_error && p.last_error_at > p.last_ok_at" type="warning" show-icon :message="`${ago(p.last_error_at)}失败：${p.last_error}`" />
        </div>
      </section>
    </a-spin>

    <!-- 添加 -->
    <a-modal v-model:open="add.open" title="添加搜索服务" ok-text="添加并测试" cancel-text="取消" :confirm-loading="add.busy" :ok-button-props="{ disabled: !addReady }" @ok="submitAdd">
      <a-form layout="vertical">
        <a-form-item label="服务">
          <a-radio-group v-model:value="add.kind" class="kinds" @change="onKind">
            <a-radio v-for="k in kindOptions" :key="k.value" :value="k.value">
              {{ k.label }} <InfoTip :text="KIND_TIPS[k.value] ?? ''" />
            </a-radio>
          </a-radio-group>
        </a-form-item>
        <a-form-item label="名字">
          <a-input v-model:value="add.name" :maxlength="40" />
        </a-form-item>
        <a-form-item v-if="add.kind === 'searxng'" label="地址">
          <a-input v-model:value="add.url" autocomplete="off" class="mono" placeholder="https://search.example.com" @press-enter="submitAdd" />
        </a-form-item>
        <a-form-item v-if="add.kind === 'searxng'">
          <template #label>API Key（选填） <InfoTip :text="KEY_TIP_SEARXNG" /></template>
          <a-input-password v-model:value="add.key" autocomplete="off" class="mono" @press-enter="submitAdd" />
        </a-form-item>
        <a-form-item v-else>
          <template #label>API Key <InfoTip text="Key 只保存在服务器，用主密钥加密存储；后台只显示前后 4 位，不会下发给 worker 与客户端。" /></template>
          <a-input-password v-model:value="add.key" autocomplete="off" class="mono" @press-enter="submitAdd" />
        </a-form-item>
      </a-form>
    </a-modal>

    <!-- 改名 / 换 Key -->
    <a-modal v-model:open="edit.open" :title="`编辑 ${edit.p?.name ?? ''}`" ok-text="保存" cancel-text="取消" :confirm-loading="edit.busy" :ok-button-props="{ disabled: !edit.name.trim() }" @ok="submitEdit">
      <a-form layout="vertical">
        <a-form-item label="名字">
          <a-input v-model:value="edit.name" :maxlength="40" />
        </a-form-item>
        <a-form-item v-if="edit.p?.kind === 'searxng'" label="地址">
          <a-input v-model:value="edit.url" autocomplete="off" class="mono" placeholder="https://search.example.com" />
        </a-form-item>
        <a-form-item>
          <template #label>新的 API Key <InfoTip text="留空则不更换。" /></template>
          <a-input-password v-model:value="edit.key" autocomplete="off" class="mono" :placeholder="`当前 ${edit.p?.key_hint ?? ''}`" />
        </a-form-item>
      </a-form>
    </a-modal>

    <!-- 测试 -->
    <a-modal v-model:open="tester.open" :title="`测试 · ${tester.p?.name ?? ''}`" :footer="null" width="640px">
      <div class="test-bar">
        <a-input v-model:value="tester.query" :maxlength="100" placeholder="搜索词" @press-enter="runTest" />
        <a-button type="primary" :loading="tester.busy" @click="runTest">搜索</a-button>
      </div>
      <a-spin :spinning="tester.busy">
        <template v-if="tester.result">
          <a-alert v-if="!tester.result.ok" type="error" show-icon :message="tester.result.error" />
          <template v-else>
            <div class="muted small">{{ tester.result.results.length }} 条结果，{{ ((tester.result.ms || 0) / 1000).toFixed(1) }} 秒</div>
            <ol class="results">
              <li v-for="r in tester.result.results" :key="r.url">
                <a :href="r.url" target="_blank" rel="noopener noreferrer">{{ r.title || r.url }}</a>
                <div class="muted small">{{ r.site }}<template v-if="r.published"> · {{ r.published.slice(0, 10) }}</template></div>
                <div class="snippet">{{ r.content }}</div>
              </li>
            </ol>
          </template>
        </template>
        <div v-else class="placeholder" />
      </a-spin>
    </a-modal>
  </div>
</template>

<style scoped>
.keynote {
  display: inline-flex;
  align-items: center;
  gap: 5px;
  font-size: 12.5px;
  color: var(--lm-text-2);
  background: var(--lm-surface-2);
  border: 1px solid var(--lm-border);
  border-radius: 999px;
  padding: 2px 10px;
}
.lead {
  color: var(--lm-text-2);
  font-size: 13px;
  margin: 0 0 16px;
}
.row {
  display: flex;
  gap: 12px;
}
.order {
  display: flex;
  flex-direction: column;
  align-items: center;
  gap: 2px;
}
.rank {
  font-size: 12px;
  color: var(--lm-text-2);
  font-variant-numeric: tabular-nums;
}
.body {
  flex: 1;
  min-width: 0;
}
.off {
  color: var(--lm-text-3, var(--lm-text-2));
}
.meta {
  display: flex;
  flex-wrap: wrap;
  gap: 6px 20px;
  font-size: 12.5px;
  color: var(--lm-text-2);
  margin: -4px 0 10px;
}
.kinds {
  display: flex;
  flex-direction: column;
  gap: 8px;
}
.test-bar {
  display: flex;
  gap: 8px;
  margin-bottom: 12px;
}
.results {
  padding-left: 20px;
  margin: 8px 0 0;
  max-height: 420px;
  overflow: auto;
}
.results li {
  margin-bottom: 10px;
}
.snippet {
  font-size: 12.5px;
  color: var(--lm-text-2);
  display: -webkit-box;
  -webkit-line-clamp: 3;
  -webkit-box-orient: vertical;
  overflow: hidden;
}
.small {
  font-size: 12px;
}
.placeholder {
  min-height: 80px;
}
</style>
