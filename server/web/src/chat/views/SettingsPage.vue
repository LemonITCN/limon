<script setup lang="ts">
import { computed, defineAsyncComponent, type Component } from 'vue'
import { useRoute, useRouter } from 'vue-router'
import { BellRing, BookOpen, Bot, Brain, ChevronLeft, ChevronRight, KeyRound, LockKeyhole, Palette, Plug, ScrollText, UserRound } from 'lucide-vue-next'
import PageHeader from '../components/PageHeader.vue'
import { ui } from '../ui'

// 设置（docs/ui.md 3.9、6.3）：宽屏左侧分栏，窄屏先列表后进入
const route = useRoute()
const router = useRouter()

const SECTIONS: { key: string; label: string; icon: Component; comp: Component }[] = [
  { key: 'account', label: '账号', icon: UserRound, comp: defineAsyncComponent(() => import('../settings/AccountSection.vue')) },
  { key: 'security', label: '安全', icon: KeyRound, comp: defineAsyncComponent(() => import('../settings/SecuritySection.vue')) },
  { key: 'credentials', label: '网站密码', icon: LockKeyhole, comp: defineAsyncComponent(() => import('../settings/CredentialsSection.vue')) },
  { key: 'agents', label: '智能体', icon: Bot, comp: defineAsyncComponent(() => import('../settings/AgentsSection.vue')) },
  { key: 'skills', label: 'Skills', icon: BookOpen, comp: defineAsyncComponent(() => import('../settings/SkillsSection.vue')) },
  { key: 'memory', label: '记忆', icon: Brain, comp: defineAsyncComponent(() => import('../settings/MemorySection.vue')) },
  { key: 'instructions', label: '指令', icon: ScrollText, comp: defineAsyncComponent(() => import('../settings/InstructionsSection.vue')) },
  { key: 'mcp', label: 'MCP 插件', icon: Plug, comp: defineAsyncComponent(() => import('../settings/McpSection.vue')) },
  { key: 'notify', label: '通知', icon: BellRing, comp: defineAsyncComponent(() => import('../settings/NotifySection.vue')) },
  { key: 'appearance', label: '外观与关于', icon: Palette, comp: defineAsyncComponent(() => import('../settings/AppearanceSection.vue')) },
]

const param = computed(() => (typeof route.params.section === 'string' ? route.params.section : ''))
const current = computed(() => SECTIONS.find((s) => s.key === param.value) ?? (ui.compact ? null : SECTIONS[0]))

function go(key: string) {
  router.replace('/settings/' + key)
}
</script>

<template>
  <div class="cpage">
    <PageHeader :title="ui.compact && current ? current.label : '设置'" />
    <div class="body" :class="{ compact: ui.compact }">
      <nav v-if="!ui.compact || !current" class="nav">
        <button v-for="s in SECTIONS" :key="s.key" type="button" class="ni" :class="{ on: current?.key === s.key }" @click="go(s.key)">
          <component :is="s.icon" :size="16" />
          <span>{{ s.label }}</span>
          <ChevronRight v-if="ui.compact" :size="16" class="chev" />
        </button>
      </nav>
      <div v-if="current" class="content">
        <button v-if="ui.compact" type="button" class="back" @click="router.replace('/settings')"><ChevronLeft :size="16" />设置</button>
        <div class="inner">
          <component :is="current.comp" :key="current.key" />
        </div>
      </div>
    </div>
  </div>
</template>

<style scoped>
.cpage {
  display: flex;
  flex-direction: column;
  height: 100%;
  min-height: 0;
}
.body {
  flex: 1;
  min-height: 0;
  display: flex;
}
.nav {
  width: 210px;
  flex: none;
  padding: 12px 8px;
  border-right: 1px solid var(--lm-border);
  overflow-y: auto;
}
.body.compact .nav {
  width: 100%;
  border-right: 0;
  padding: 8px 10px;
}
.ni {
  display: flex;
  align-items: center;
  gap: 10px;
  width: 100%;
  height: 38px;
  padding: 0 12px;
  border: 0;
  border-radius: 9px;
  background: transparent;
  color: var(--lm-text-2);
  font-size: 14px;
  text-align: left;
  cursor: pointer;
}
.body.compact .ni {
  height: 48px;
  color: var(--lm-text);
}
.ni:hover {
  background: var(--ch-hover);
  color: var(--lm-text);
}
.ni.on {
  background: var(--ch-active);
  color: var(--lm-text);
  font-weight: 550;
}
.chev {
  margin-left: auto;
  color: var(--lm-text-3);
}
.content {
  flex: 1;
  min-width: 0;
  overflow-y: auto;
}
.inner {
  max-width: 820px;
  padding: 20px 28px 48px;
}
.body.compact .inner {
  padding: 8px 16px 40px;
}
.back {
  display: inline-flex;
  align-items: center;
  gap: 2px;
  margin: 10px 0 0 8px;
  border: 0;
  background: transparent;
  color: var(--lm-text-2);
  font-size: 13.5px;
  cursor: pointer;
}
</style>
