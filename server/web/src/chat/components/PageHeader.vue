<script setup lang="ts">
import { Menu as MenuIcon, PanelLeftOpen } from 'lucide-vue-next'
import { openSide, ui } from '../ui'

// 定时任务、通知、设置等页面的顶栏：窄屏或侧栏收起时左侧有展开按钮
defineProps<{ title: string }>()
</script>

<template>
  <header class="ph">
    <button v-if="ui.narrow || ui.sideCollapsed" type="button" class="ib" aria-label="会话列表" @click="openSide">
      <MenuIcon v-if="ui.narrow" :size="19" />
      <PanelLeftOpen v-else :size="18" />
    </button>
    <h1 class="t">{{ title }}</h1>
    <slot name="title-extra" />
    <div class="sp" />
    <slot />
  </header>
</template>

<style scoped>
.ph {
  display: flex;
  align-items: center;
  gap: 8px;
  height: 54px;
  padding: 0 16px;
  flex: none;
  border-bottom: 1px solid var(--lm-border);
  background: var(--ch-main);
}
.ib {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  width: 34px;
  height: 34px;
  margin-left: -6px;
  border: 0;
  border-radius: 8px;
  background: transparent;
  color: var(--lm-text-2);
  cursor: pointer;
}
.ib:hover {
  background: var(--ch-hover);
  color: var(--lm-text);
}
.t {
  margin: 0;
  font-size: 16px;
  font-weight: 650;
}
.sp {
  flex: 1;
}
</style>
