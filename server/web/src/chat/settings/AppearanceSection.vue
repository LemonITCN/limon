<script setup lang="ts">
import { Monitor, Moon, Sun } from 'lucide-vue-next'
import { prefs, type ThemeMode } from '@/stores/prefs'
import Mascot from '../components/Mascot.vue'
import { chat, chatPrefs, savePrefs } from '../store'
import { isMac } from '../util'

// 外观（主题、发送快捷键）与关于
const THEMES: { value: ThemeMode; label: string; icon: unknown }[] = [
  { value: 'system', label: '跟随系统', icon: Monitor },
  { value: 'light', label: '浅色', icon: Sun },
  { value: 'dark', label: '深色', icon: Moon },
]
const host = window.location.host
function setSendKey(v: 'enter' | 'mod') {
  chatPrefs.sendKey = v
  savePrefs()
}
</script>

<template>
  <div>
    <h2 class="ch-h2">外观</h2>
    <div class="ch-card">
      <div class="ch-row wrap">
        <div class="lbl">主题</div>
        <div class="themes">
          <button v-for="t in THEMES" :key="t.value" type="button" class="th" :class="{ on: prefs.theme === t.value }" @click="prefs.theme = t.value">
            <component :is="t.icon" :size="16" />{{ t.label }}
          </button>
        </div>
      </div>
      <div class="ch-row wrap">
        <div class="lbl">发送消息</div>
        <a-radio-group :value="chatPrefs.sendKey" @update:value="setSendKey">
          <a-radio value="enter">Enter 发送，Shift+Enter 换行</a-radio>
          <a-radio value="mod">{{ isMac ? '⌘' : 'Ctrl' }}+Enter 发送，Enter 换行</a-radio>
        </a-radio-group>
      </div>
    </div>

    <h2 class="ch-h2 gap">关于</h2>
    <div class="ch-card">
      <div class="ch-row">
        <Mascot :size="40" />
        <div class="lbl">Limon<div class="sub">私人 AI 管家 · 网页版</div></div>
      </div>
      <div class="ch-row">
        <div class="lbl">服务器版本</div>
        <span class="secondary mono">{{ chat.serverVersion || '—' }}</span>
      </div>
      <div class="ch-row">
        <div class="lbl">服务器地址</div>
        <span class="secondary mono">{{ host }}</span>
      </div>
    </div>
  </div>
</template>

<style scoped>
.wrap {
  flex-wrap: wrap;
}
.themes {
  display: flex;
  gap: 8px;
  flex-wrap: wrap;
}
.th {
  display: inline-flex;
  align-items: center;
  gap: 6px;
  height: 34px;
  padding: 0 12px;
  border: 1px solid var(--lm-border);
  border-radius: 9px;
  background: transparent;
  color: var(--lm-text-2);
  cursor: pointer;
}
.th:hover {
  color: var(--lm-text);
}
.th.on {
  border-color: var(--lm-accent);
  background: var(--lm-accent-bg);
  color: var(--lm-text);
}
.gap {
  margin-top: 28px;
}
</style>
