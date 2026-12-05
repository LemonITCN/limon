<script setup lang="ts">
import { computed } from 'vue'
import { colorHex, iconOf } from '@/utils/agent'

// 智能体头像：颜色圆角方块 + 白色线条图标（docs/platform.md 1.1）
const props = withDefaults(defineProps<{ icon?: string; color?: string; size?: number }>(), { icon: 'bot', color: 'lemon', size: 30 })
const comp = computed(() => iconOf(props.icon))
const bg = computed(() => colorHex(props.color))
</script>

<template>
  <span class="badge" :style="{ width: size + 'px', height: size + 'px', background: bg }">
    <component :is="comp" :size="Math.round(size * 0.55)" :stroke-width="1.9" color="#FFFFFF" />
  </span>
</template>

<style scoped>
.badge {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  border-radius: 8px;
  flex: none;
}
</style>
