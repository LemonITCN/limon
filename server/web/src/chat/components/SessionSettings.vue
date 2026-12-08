<script setup lang="ts">
import { computed } from 'vue'
import { Check, Monitor, Pencil, Pin, PinOff, Shield, ShieldAlert, ShieldCheck, Trash2 } from 'lucide-vue-next'
import AgentBadge from '@/components/AgentBadge.vue'
import InfoTip from '@/components/InfoTip.vue'
import Mascot from './Mascot.vue'
import ModelPicker from './ModelPicker.vue'
import type { SessionCtl } from '../session'
import * as api from '../api'
import { chat } from '../store'
import { askDelete, askRename, togglePin } from '../actions'
import { ui } from '../ui'
import { osLabel } from '@/utils/format'
import { useRouter } from 'vue-router'

// 会话设置（docs/ui.md 3.6）：模型、引用的 worker、权限档位、MCP 开关、记忆开关；已有会话立即保存
const props = defineProps<{ ctl: SessionCtl; open: boolean }>()
const emit = defineEmits<{ 'update:open': [v: boolean] }>()
const router = useRouter()
const ctl = props.ctl
const s = ctl.s

const PERMS: { value: api.Permission; label: string; desc: string; icon: unknown }[] = [
  { value: 'full', label: '完全信任', desc: '模型直接执行所有操作', icon: ShieldCheck },
  { value: 'confirm', label: '危险操作需确认', desc: '删除、覆盖、关机等先问你', icon: ShieldAlert },
  { value: 'readonly', label: '只读', desc: '只能查看，不能改动任何东西', icon: Shield },
]

function mcpState(m: api.SessionMcp) {
  if (!m.enabled) return '已停用'
  switch (m.status?.state) {
    case 'connected':
      return `已连接 · ${m.status.tools?.length ?? 0} 个工具`
    case 'connecting':
      return '正在连接'
    case 'error':
      return '出错' + (m.status.error ? '：' + m.status.error : '')
    case 'offline':
      return 'Worker 离线'
    default:
      return '已停用'
  }
}

const memoryForced = computed(() => ctl.agent.value && !ctl.agent.value.capabilities.memory)
/** 服务器配了搜索服务、智能体允许联网时才显示联网搜索开关 */
const webSearchShown = computed(() => !!chat.me?.web_search_available && (ctl.agent.value?.capabilities.web ?? true))

async function del() {
  if (!s.session) return
  if (await askDelete(s.session)) {
    emit('update:open', false)
    router.replace('/')
  }
}
</script>

<template>
  <a-drawer
    :open="open"
    :placement="ui.compact ? 'bottom' : 'right'"
    :size="ui.compact ? '85%' : 380"
    title="会话设置"
    :styles="{ body: { padding: '8px 20px 24px' } }"
    @update:open="(v: boolean) => emit('update:open', v)"
  >
    <section class="sec">
      <div class="st">智能体</div>
      <div class="agent">
        <AgentBadge v-if="ctl.agent.value" :icon="ctl.agent.value.icon" :color="ctl.agent.value.color" :size="28" />
        <Mascot v-else :size="28" />
        <div>
          <div class="an">{{ ctl.agent.value?.name || 'Limon' }}</div>
          <div v-if="ctl.agent.value?.description" class="ad">{{ ctl.agent.value.description }}</div>
        </div>
      </div>
    </section>

    <section class="sec">
      <div class="st">模型</div>
      <ModelPicker :model="s.model" :effort="s.reasoningEffort" block @select="ctl.setModel" @effort="ctl.setReasoningEffort" />
    </section>

    <section v-if="ctl.computerAllowed.value" class="sec">
      <div class="st">引用的 Worker <InfoTip text="引用后模型可以在这台电脑上执行命令、读写文件、截屏等。不引用任何 Worker 就是纯聊天；模型需要用没引用的电脑时会先问你。" /></div>
      <div v-if="!chat.workers.length" class="muted">没有分配给你的 Worker</div>
      <button v-for="w in chat.workers" :key="w.id" type="button" class="wrow" @click="ctl.toggleWorker(w.id)">
        <span class="box" :class="{ on: s.workers.includes(w.id) }"><Check v-if="s.workers.includes(w.id)" :size="12" :stroke-width="3" /></span>
        <Monitor :size="16" class="mic" />
        <span class="wm">
          <span class="wn">{{ w.name }}</span>
          <span class="ws"><span class="dot" :class="{ on: w.online }" />{{ w.online ? '在线' : '离线' }} · {{ osLabel(w.os) }}</span>
        </span>
      </button>
    </section>

    <section class="sec">
      <div class="st">权限档位</div>
      <button v-for="p in PERMS" :key="p.value" type="button" class="prow" :class="{ on: s.permission === p.value }" @click="ctl.setPermission(p.value)">
        <component :is="p.icon" :size="17" class="pic" />
        <span class="pm">
          <span class="pn">{{ p.label }}</span>
          <span class="pd">{{ p.desc }}</span>
        </span>
        <Check v-if="s.permission === p.value" :size="16" class="ck" />
      </button>
    </section>

    <section class="sec">
      <div class="st">MCP <span class="cnt">{{ ctl.enabledMcpCount.value }} 个启用</span></div>
      <div v-if="s.mcpLoading && !s.mcpGroups.length" class="muted">正在加载…</div>
      <div v-else-if="!s.mcpGroups.length" class="muted">没有可用的 MCP</div>
      <div v-for="g in s.mcpGroups" :key="g.key" class="mg">
        <div class="mgt">{{ g.title }}</div>
        <div v-if="!g.items.length" class="muted small">这台 Worker 没有 MCP</div>
        <div v-for="m in g.items" :key="m.id" class="mrow">
          <span class="mm">
            <span class="mn">{{ m.name }}</span>
            <span class="ms" :class="{ bad: m.status?.state === 'error' }">{{ mcpState(m) }}</span>
          </span>
          <a-switch size="small" :checked="m.enabled && !s.disabledMcp.includes(m.id)" :disabled="!m.enabled" @change="(v: unknown) => ctl.setMcp(m.id, !!v)" />
        </div>
      </div>
    </section>

    <section v-if="webSearchShown" class="sec">
      <div class="st">联网 <InfoTip text="打开后模型可以在需要时上网搜索最新信息，回答里会注明来源。关闭后不再搜索，但你发来的网址仍然可以打开阅读。" /></div>
      <div class="mrow">
        <span class="mn">联网搜索</span>
        <a-switch size="small" :checked="s.webSearch" @change="(v: unknown) => ctl.setWebSearch(!!v)" />
      </div>
    </section>

    <section class="sec">
      <div class="st">记忆 <InfoTip text="使用记忆：这个会话能读到你的记忆。贡献记忆：这个会话里的内容可以写进记忆、被后台整理。两个都关就是无痕会话。" /></div>
      <div class="mrow">
        <span class="mn">使用记忆</span>
        <a-switch size="small" :checked="s.useMemory" :disabled="!!memoryForced" @change="(v: unknown) => ctl.setUseMemory(!!v)" />
      </div>
      <div class="mrow">
        <span class="mn">贡献记忆</span>
        <a-switch size="small" :checked="s.contributeMemory" :disabled="!!memoryForced" @change="(v: unknown) => ctl.setContributeMemory(!!v)" />
      </div>
      <div v-if="memoryForced" class="muted small">这个智能体关闭了记忆能力</div>
    </section>

    <section v-if="s.session" class="sec acts">
      <button type="button" class="act" @click="askRename(s.session)"><Pencil :size="15" />重命名</button>
      <button type="button" class="act" @click="togglePin(s.session)"><component :is="s.session.pinned ? PinOff : Pin" :size="15" />{{ s.session.pinned ? '取消置顶' : '置顶' }}</button>
      <button type="button" class="act danger" @click="del"><Trash2 :size="15" />删除会话</button>
    </section>
  </a-drawer>
</template>

<style scoped>
.sec {
  padding: 14px 0;
  border-bottom: 1px solid var(--lm-border);
}
.sec:last-child {
  border-bottom: 0;
}
.st {
  display: flex;
  align-items: center;
  gap: 2px;
  font-size: 12.5px;
  font-weight: 600;
  color: var(--lm-text-2);
  margin-bottom: 8px;
}
.cnt {
  margin-left: 6px;
  font-weight: 400;
  color: var(--lm-text-3);
}
.muted {
  color: var(--lm-text-3);
  font-size: 13px;
}
.small {
  font-size: 12px;
}
.agent {
  display: flex;
  align-items: center;
  gap: 10px;
}
.an {
  font-weight: 600;
}
.ad {
  font-size: 12.5px;
  color: var(--lm-text-2);
}
.wrow,
.prow,
.act {
  display: flex;
  align-items: center;
  gap: 10px;
  width: 100%;
  padding: 8px;
  border: 0;
  border-radius: 9px;
  background: transparent;
  color: var(--lm-text);
  text-align: left;
  cursor: pointer;
}
.wrow:hover,
.prow:hover,
.act:hover {
  background: var(--ch-hover);
}
.box {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  width: 16px;
  height: 16px;
  border: 1.5px solid var(--lm-border);
  border-radius: 4px;
  flex: none;
}
.box.on {
  background: var(--lm-brand);
  border-color: var(--lm-brand);
  color: var(--lm-on-brand);
}
.mic,
.pic {
  color: var(--lm-text-2);
  flex: none;
}
.wm,
.pm,
.mm {
  display: flex;
  flex-direction: column;
  min-width: 0;
  flex: 1;
}
.wn,
.pn,
.mn {
  font-size: 13.5px;
  font-weight: 550;
}
.ws,
.pd,
.ms {
  display: inline-flex;
  align-items: center;
  gap: 5px;
  font-size: 12px;
  color: var(--lm-text-3);
}
.ms.bad {
  color: var(--lm-danger);
}
.dot {
  width: 6px;
  height: 6px;
  border-radius: 50%;
  background: var(--lm-text-3);
}
.dot.on {
  background: var(--lm-success);
}
.prow.on {
  background: var(--ch-active);
}
.ck {
  color: var(--lm-accent-text);
}
.mg + .mg {
  margin-top: 8px;
}
.mgt {
  font-size: 12px;
  color: var(--lm-text-3);
  margin: 4px 0;
}
.mrow {
  display: flex;
  align-items: center;
  gap: 10px;
  padding: 6px 0;
}
.mrow .mn {
  flex: 1;
}
.acts {
  display: flex;
  flex-direction: column;
  gap: 2px;
}
.act.danger {
  color: var(--lm-danger);
}
</style>
