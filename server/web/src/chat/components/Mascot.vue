<script setup lang="ts">
import mascot from '@/assets/mascot.svg'

// 柠檬宝宝（透明底吉祥物）
withDefaults(defineProps<{ size?: number }>(), { size: 32 })
</script>

<template>
  <img :src="mascot" :width="size" :height="size" alt="Limon" class="mascot" draggable="false" />
</template>

<style scoped>
.mascot {
  display: block;
  flex: none;
  user-select: none;
}
</style>
