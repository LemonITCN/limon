<script setup lang="ts">
import { computed } from 'vue'
import { iconOf } from '@/utils/agent'

// 智能体头像：颜色底 + 线条图标
const props = withDefaults(defineProps<{ icon?: string; color?: string; size?: number }>(), { icon: 'bot', color: '#FFE73C', size: 30 })
const comp = computed(() => iconOf(props.icon))
</script>

<template>
  <span class="badge" :style="{ width: size + 'px', height: size + 'px', background: color || '#FFE73C' }">
    <component :is="comp" :size="Math.round(size * 0.55)" :stroke-width="1.8" color="#1F2328" />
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
